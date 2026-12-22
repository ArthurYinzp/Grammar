import AppKit
import GrammarChecks
import GrammarCore

/// The paragraph an action works on, as it was when the list opened.
struct ParagraphTarget {
    let surface: TextSurface
    let pid: pid_t
    /// The whole text `range` refers to.
    let text: String
    let range: NSRange
    /// Where the paragraph is on screen (Cocoa), or the field when the app gives no text positions.
    let rect: CGRect?

    var paragraph: String { (text as NSString).substring(with: range) }
    /// The paragraph holds a mention or an attachment (an object replacement character), which a rewrite would delete.
    var holdsObject: Bool { paragraph.contains("\u{FFFC}") }
}

/// The thin bar on the left of the paragraph with the caret. Subscribes to `ActiveSurfaceHub` snapshots (it works
/// with "Underline mistakes as I type" off too) and opens the action list on a click. No text leaves the Mac here:
/// the paragraph is only located and measured. Apps that give no text positions get no bar; ⌃⌥P opens the list there.
@MainActor
final class ParagraphGutterController {
    /// Narrow hooks into the paragraph action popup, wired by `AppDelegate` so `ParagraphGutterController` stays
    /// decoupled from `ParagraphActionsController`.
    struct MenuHooks {
        let isOpen: () -> Bool
        let open: (ParagraphTarget) -> Void
        let close: () -> Void
    }

    private let settings: AppSettings
    private let messages: MessagePresenter
    private let menu: MenuHooks

    private let surfaceHub: ActiveSurfaceHub
    private let bar = ParagraphBarPanel()
    /// The latest shared snapshot of the text area the caret is in.
    private var snapshot: ActiveSurfaceHub.Snapshot?
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []
    /// Notices window moves and layout changes the app doesn't announce, while the bar is up.
    private var timer: Timer?
    private var shownFrame: CGRect?
    /// The code blocks of the text last looked at.
    private var code: (text: String, blocks: [NSRange]) = ("", [])

    init(settings: AppSettings, messages: MessagePresenter, menu: MenuHooks,
         surfaceHub: ActiveSurfaceHub) {
        self.settings = settings
        self.messages = messages
        self.menu = menu
        self.surfaceHub = surfaceHub
        surfaceHub.addSnapshotFocusHandler { [weak self] snapshot, _, _ in
            self?.focusChanged(snapshot)
        }
        surfaceHub.addSnapshotEditHandler { [weak self] snapshot, _ in
            self?.editChanged(snapshot)
        }
        bar.onClick = { [weak self] in self?.barClicked() }
    }

    deinit {
        pending?.cancel()
        timer?.invalidate()
        monitors.forEach { NSEvent.removeMonitor($0) }
    }

    // MARK: On and off

    /// The switch in Settings changed, or the app launched.
    func update() {
        if settings.paragraphBar {
            surfaceHub.setGutter(true)
        } else {
            surfaceHub.setGutter(false)
            snapshot = nil
            hide()
        }
    }

    /// The rules for which apps to follow changed, or Accessibility was just granted.
    func retarget() { surfaceHub.retarget() }

    // MARK: Following the caret

    private func focusChanged(_ next: ActiveSurfaceHub.Snapshot?) {
        guard settings.paragraphBar else { return }
        guard let next else {
            snapshot = nil
            if !menu.isOpen() { hide() }
            return
        }
        let sameSurface = snapshot.map {
            $0.pid == next.pid && ($0.surface === next.surface || $0.surface.owns(next.element))
        } ?? false
        snapshot = next
        if !sameSurface, !menu.isOpen() { hide() }
        refresh(after: 0.1, freshSnapshot: next.surface.textFollowsScroll)
    }

    private func editChanged(_ next: ActiveSurfaceHub.Snapshot) {
        guard settings.paragraphBar else { return }
        if let current = snapshot, next.generation < current.generation { return }
        snapshot = next
        refresh(after: 0.15)
    }

    /// Looks for the caret's paragraph again and moves the bar there.
    /// `freshSnapshot`: re-read text, selection and focused page element from AX (used after scroll, drag, Space or
    /// display changes so paginated/scroll-following surfaces never stay stuck on an old page's snapshot).
    func refresh(after delay: TimeInterval = 0.05, freshSnapshot: Bool = false) {
        pending?.cancel()
        guard settings.paragraphBar, snapshot != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.place(freshSnapshot: freshSnapshot) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshSnapshotIfNeeded(_ current: ActiveSurfaceHub.Snapshot, force: Bool) -> ActiveSurfaceHub.Snapshot {
        guard force || current.surface.textFollowsScroll else { return current }
        guard !AX.secureInputIsOn, !current.surface.isSecure else { return current }
        // In paginated apps (Word, Pages, LibreOffice, Notion), scrolling or crossing a page can move focus to a
        // different page element without posting a focus-change notification.
        if let focused = AX.focusedElement(pid: current.pid), !AX.isSecureField(focused),
           !CFEqual(focused, current.element), !current.surface.owns(focused),
           SurfaceResolver.isCheckableElement(focused) {
            let resolved = SurfaceResolver.surface(for: focused, pid: current.pid)
            return surfaceHub.capture(element: focused, surface: resolved, pid: current.pid)
        }
        return surfaceHub.capture(element: current.element, surface: current.surface, pid: current.pid)
    }

    private func place(freshSnapshot: Bool = false) {
        // The list keeps the bar of the paragraph it was opened on.
        guard !menu.isOpen() else { return }
        guard var snap = snapshot, NSWorkspace.shared.frontmostApplication?.processIdentifier == snap.pid else {
            logNoBar("no paragraph at the caret")
            return hide()
        }
        if freshSnapshot {
            snap = refreshSnapshotIfNeeded(snap, force: true)
            snapshot = snap
        }
        var target = locate(snap)
        if target == nil, !freshSnapshot, snap.surface.textFollowsScroll {
            // Text window moved across a page break before an edit/focus event arrived: refresh once and retry.
            snap = refreshSnapshotIfNeeded(snap, force: true)
            snapshot = snap
            target = locate(snap)
        }
        guard let t = target else {
            logNoBar("no paragraph at the caret")
            return hide()
        }
        guard let rect = t.rect else {
            // Scrolled out of view (or an app without text positions): scrolling may bring it back.
            lastRect = nil
            bar.hide()
            logNoBar("no position for \(t.range.length) UTF-16 at \(t.range.location)")
            return watch()
        }
        // Positions lag in Chromium editors: the bar shows once two measurements agree.
        if snap.surface.settlesLate, rect != lastRect {
            lastRect = rect
            return refresh(after: 0.12, freshSnapshot: false)
        }
        lastRect = rect
        shownFrame = snap.surface.frame()
        lastReason = nil
        if bar.show(beside: rect) { Log.write("paragraph: bar shown, \(t.range.length) UTF-16") }
        watch()
    }

    private var lastRect: CGRect?
    private var lastReason: String?

    /// Why there is no bar, once per reason: an app where it never shows says so in the log. Lengths only, no text.
    private func logNoBar(_ why: String) {
        guard let snap = snapshot, Log.enabled else { return }
        let s = snap.surface, n = snap.text.map { ($0 as NSString).length }
        let reason = why + " in \(NSRunningApplication(processIdentifier: snap.pid)?.bundleIdentifier ?? "?"): text \(n ?? -1)"
            + ", selection \(snap.selection.map(NSStringFromRange) ?? "nil")"
            + ", visible \(s.visibleCharacterRange().map(NSStringFromRange) ?? "nil")"
            + ", clip \(s.visibleFrame().map { NSStringFromRect($0) } ?? "nil")"
        guard reason != lastReason else { return }
        lastReason = reason
        Log.write("paragraph: no bar, " + reason)
    }

    /// The caret's paragraph in `snap`, with its visible part on screen. Nil: no paragraph to work on there.
    private func locate(_ snap: ActiveSurfaceHub.Snapshot) -> ParagraphTarget? {
        guard !AX.secureInputIsOn, !snap.surface.isSecure,
              let text = snap.text, let caret = snap.selection?.location else { return nil }
        if text != code.text { code = (text, settings.protectTokens ? CodeDetector.blocks(in: text) : []) }
        guard let range = ParagraphLocator.paragraph(at: caret, in: text, code: code.blocks) else { return nil }
        return ParagraphTarget(surface: snap.surface, pid: snap.pid, text: text, range: range,
                               rect: Self.rect(of: range, in: text, on: snap.surface, caret: caret))
    }

    /// The part of the paragraph on screen. Uses a single O(1) `bounds` call on the fast path to stay low-power;
    /// falls back to the caret's visible character line (and `lineRects` only for short spans) when a paragraph
    /// crosses a page boundary and whole-range bounds fail or return a stale visible range.
    static func rect(of range: NSRange, in text: String, on surface: TextSurface, caret: Int? = nil) -> CGRect? {
        let clip = surface.visibleFrame()
        func clipped(_ candidate: CGRect) -> CGRect? {
            guard candidate.height > 1, candidate.width > 1 else { return nil }
            guard let clip else { return candidate }
            let seen = candidate.intersection(clip)
            return seen.isNull || seen.height < 6 ? nil : seen
        }
        func measureFast(_ r: NSRange) -> CGRect? {
            guard r.length > 0 else { return nil }
            if let found = surface.bounds(r, text: text).flatMap(clipped) { return found }
            // Keep `lineRects` (which can walk characters on wrapped text) strictly bounded for low power.
            if r.length <= 160, let lines = surface.lineRects(r, in: text) {
                let visibleLines = lines.compactMap(clipped)
                if let first = visibleLines.first {
                    return visibleLines.dropFirst().reduce(first) { $0.union($1) }
                }
            }
            return nil
        }

        if let v = surface.visibleCharacterRange(), v.length > 0 {
            let hit = NSIntersectionRange(range, v)
            if hit.length > 0, let found = measureFast(hit) { return found }
        } else if let found = measureFast(range) {
            return found
        }

        // Cross-page fallback: right after a page break, full-paragraph bounds or visibleCharacterRange can fail
        // or lag. Anchor to the caret's character line inside this paragraph (O(1) single AX call).
        if let caret {
            let ns = text as NSString
            let clamped = max(range.location, min(caret, max(range.location, NSMaxRange(range) - 1)))
            if clamped >= range.location, clamped < NSMaxRange(range), clamped < ns.length {
                let charRange = ns.rangeOfComposedCharacterSequence(at: clamped)
                if let found = surface.bounds(charRange, text: text).flatMap(clipped) {
                    return found
                }
            }
        }
        return nil
    }

    private func hide() {
        pending?.cancel()
        lastRect = nil
        bar.hide()
        unwatch()
    }

    // MARK: While the bar is up

    private func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let snap = self.snapshot, !self.menu.isOpen() else { return }
                if snap.surface.frame() != self.shownFrame { self.refresh() }
            }
        }
        // A scroll or a drag (of the window, or a selection) moves the text away from the bar: it comes back after
        // refreshing the snapshot so paginated / scroll-following documents follow the new page immediately.
        let moved: (TimeInterval) -> (NSEvent) -> Void = { [weak self] delay in { _ in
            MainActor.assumeIsolated {
                guard let self, !self.menu.isOpen() else { return }
                self.bar.hide()
                self.refresh(after: delay, freshSnapshot: true)
            }
        } }
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: moved(0.25)),
                    NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: moved(0.3))].compactMap { $0 }
    }

    private func unwatch() {
        timer?.invalidate()
        timer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    // MARK: Opening the list

    private func barClicked() {
        if menu.isOpen() { return menu.close() }
        guard let snap = snapshot, let t = locate(snap) else { return hide() }
        menu.open(t)
    }

    /// ⌃⌥P: the list for the caret's paragraph, also where there is no bar. Says why when there is nothing to open.
    func openAtCaret() {
        if menu.isOpen() { return menu.close() }
        guard AX.isTrusted(prompt: false) else { return messages.showAccessibilityMissing() }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return }
        if settings.appMode(front.bundleIdentifier) == .off {
            messages.toast(.info, String(localized: "Grammar is off in \(front.localizedName ?? "this app")."), near: nil)
            return
        }
        let snap: FieldSnapshot
        do { snap = try AX.snapshot(pid: front.processIdentifier) } catch {
            return messages.showSnapshotError(error, appName: front.localizedName)
        }
        let surfaceSnapshot = surfaceHub.capture(element: snap.element, surface: snap.surface,
                                                 pid: snap.pid, text: snap.text)
        guard let t = locate(surfaceSnapshot) else { return }
        menu.open(ParagraphTarget(surface: t.surface, pid: t.pid, text: t.text, range: t.range, rect: t.rect ?? snap.frame))
    }
}

/// The bar's window: never key, so a click leaves the keyboard in the app being typed in.
@MainActor
final class ParagraphBarPanel {
    var onClick: (() -> Void)? {
        get { view.onClick }
        set { view.onClick = newValue }
    }

    private let panel: NSPanel
    private let view = BarView()
    /// Wider than the bar that is drawn, so it is easy to hit.
    private static let width: CGFloat = 14

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
    }

    /// Left of `rect`, as tall as it is; kept on the screen when the text starts at its edge.
    static func frame(beside rect: CGRect, screen: CGRect?) -> CGRect {
        let x = rect.minX - width - 2
        return CGRect(x: max(x, screen?.minX ?? x), y: rect.minY, width: width, height: rect.height)
    }

    /// True when it wasn't on screen before.
    @discardableResult
    func show(beside rect: CGRect) -> Bool {
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) }
        let f = Self.frame(beside: rect, screen: screen?.frame)
        if panel.frame != f { panel.setFrame(f, display: true) }
        guard !panel.isVisible else { return false }
        panel.level = .grammarUnderlines
        panel.orderFrontRegardless()
        return true
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        view.hovering = false
    }

    private final class BarView: NSView {
        var onClick: (() -> Void)?
        var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            toolTip = String(localized: "Paragraph actions (⌃⌥P)")
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(String(localized: "Paragraph actions"))
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
        override func accessibilityPerformPress() -> Bool { onClick?(); return true }

        override func draw(_ dirtyRect: NSRect) {
            // Nearly clear, but not clear: a fully transparent pixel lets the click through.
            NSColor.black.withAlphaComponent(0.01).setFill()
            bounds.fill()
            let w: CGFloat = hovering ? 5 : 3
            let r = NSRect(x: bounds.midX - w / 2, y: bounds.minY + 1, width: w, height: max(0, bounds.height - 2))
            NSColor(DS.brand).withAlphaComponent(hovering ? 1 : 0.6).setFill()
            NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2).fill()
        }
    }
}