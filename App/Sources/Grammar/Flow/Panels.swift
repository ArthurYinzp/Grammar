import AppKit
import GrammarCore
import SwiftUI

extension NSWindow.Level {
    /// Underlines: above `.floating` and one step above the window being typed in, so they show over text in
    /// apps whose own window floats (SideNotes raises its side panel to the menu-bar level while it's active).
    @MainActor static var grammarUnderlines: NSWindow.Level {
        NSWindow.Level(rawValue: max(NSWindow.Level.floating.rawValue, TargetWindowLevel.current()) + 1)
    }
    /// The card, bubble and toasts: one step above the underlines.
    @MainActor static var grammarPopup: NSWindow.Level { NSWindow.Level(rawValue: grammarUnderlines.rawValue + 1) }
}

/// The highest window level of the frontmost app (the one being typed in), below `.statusBar` so its own
/// menu-bar items don't count. Cached briefly: the underlines ask on every redraw.
@MainActor
enum TargetWindowLevel {
    private static var cached: (pid: pid_t, level: Int, at: Date)?

    static func current() -> Int {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return 0 }
        let pid = app.processIdentifier
        if let c = cached, c.pid == pid, Date().timeIntervalSince(c.at) < 0.5 { return c.level }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let cap = NSWindow.Level.statusBar.rawValue
        let level = list.lazy
            .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
            .compactMap { $0[kCGWindowLayer as String] as? Int }
            .filter { $0 < cap }
            .max() ?? 0
        cached = (pid, level, Date())
        return level
    }
}

/// Accepts key events (Return / Tab / Esc / arrows) without activating Grammar, so the target app stays
/// frontmost and ⌘Z there still undoes a fix.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A hosting view that takes the first click, so buttons work in a panel of an app that isn't active.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The card or toast window: borderless, transparent, non-activating, above floating windows, on every Space. The SwiftUI
/// content draws its own glass and shadow, so the window is larger than the visible shape by
/// `PanelGeometry.inset` on each side.
///
/// Content is set with `setRoot`, which replaces the hosting view's root synchronously, so the window can be
/// sized for the new content right away (a `@Published` change would only render on the next run-loop pass).
@MainActor
final class HostedPanel<Content: View> {
    let panel: NSPanel
    private let host: FirstMouseHostingView<Inset<Content>>

    init(_ root: Content, canBecomeKey: Bool) {
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        panel = canBecomeKey
            ? KeyPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: true)
            : NSPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.level = .grammarPopup  // raised again on each show (`raiseAboveTarget`)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        host = FirstMouseHostingView(rootView: Inset(content: root))
        // Intrinsic size only: `setRoot` sizes the window itself (no min/max constraints fighting it).
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
    }

    /// Puts the panel above the window being typed in; call before ordering it front.
    func raiseAboveTarget() { panel.level = .grammarPopup }

    /// Replaces the content, sizes the window to it, and returns the size of the visible shape (no inset).
    @discardableResult
    func setRoot(_ root: Content) -> CGSize {
        host.rootView = Inset(content: root)
        host.layoutSubtreeIfNeeded()
        let fit = host.intrinsicContentSize
        if fit.width > 0, fit.height > 0, fit.width.isFinite, fit.height.isFinite { panel.setContentSize(fit) }
        let i = PanelGeometry.inset
        return CGSize(width: panel.frame.width - i.leading - i.trailing, height: panel.frame.height - i.top - i.bottom)
    }

    /// Moves the window so its visible shape (not the transparent inset) has its bottom-left corner at `origin`.
    /// `animated` glides it there (`DS.Motion.glide…`), for a card moving from one word to another.
    func place(shapeOrigin origin: CGPoint, animated: Bool = false) {
        let i = PanelGeometry.inset
        let target = CGPoint(x: origin.x - i.leading, y: origin.y - i.bottom)
        guard animated, panel.frame.origin != target else {
            panel.setFrameOrigin(target)
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            let c = DS.Motion.glideControlPoints
            ctx.duration = DS.Motion.glideDuration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: c.0, c.1, c.2, c.3)
            panel.animator().setFrame(CGRect(origin: target, size: panel.frame.size), display: true)
        }
    }
}

struct Inset<Content: View>: View {
    let content: Content
    @ObservedObject private var look = PopupLook.shared
    var body: some View {
        content.padding(PanelGeometry.inset)
            // The panels live for the whole run and SwiftUI skips redrawing a glass background whose inputs
            // didn't change, so a static read of `DS.popupOpacity` would keep the value the panel first drew with.
            .environment(\.dsPopupOpacity, look.opacity)
    }
}

/// The popup opacity the popup panels draw with (`Inset`). Set by `AppSettings.popupOpacity`, so a change
/// reaches panels already created, even while one is on screen.
@MainActor
final class PopupLook: ObservableObject {
    static let shared = PopupLook()
    @Published var opacity = DS.popupOpacity
}

/// Drives the `popIn` appearance of a panel's content; layout doesn't change with it.
@MainActor
final class AppearModel: ObservableObject {
    @Published var shown = false
}

enum PanelGeometry {
    /// Room around the visible shape for the window shadow (`DS.windowShadow`: up to 30 pt blur, 26 pt down).
    /// The blur reaches about twice its radius, so a smaller inset clips the shadow to a visible rectangle.
    static let inset = EdgeInsets(top: 40, leading: 64, bottom: 104, trailing: 64)

    /// Origin (Cocoa, bottom-left) for a shape of `size` anchored to `field` (a field frame or a word rect):
    /// its left edge at `field.minX + dx` and `gap` below it. If that crosses the bottom of the visible screen
    /// frame, above the field instead. If neither fits (a field as tall as the screen), at the bottom of the
    /// visible frame. Always clamped to the visible frame with `margin`. Without a field frame, anchored below
    /// the mouse pointer.
    static func origin(for size: CGSize, field: CGRect?, gap: CGFloat, dx: CGFloat = 0, margin: CGFloat = 12) -> CGPoint {
        let anchor = field ?? CGRect(origin: NSEvent.mouseLocation, size: .zero).insetBy(dx: 0, dy: -8)
        let center = CGPoint(x: anchor.midX, y: anchor.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.first { $0.frame.intersects(anchor) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        var y = anchor.minY - gap - size.height
        if y < visible.minY + margin {
            let above = anchor.maxY + gap
            y = above + size.height <= visible.maxY - margin ? above : visible.minY + margin
        }
        var x = anchor.minX + dx
        x = max(visible.minX + margin, min(x, visible.maxX - margin - size.width))
        y = max(visible.minY + margin, min(y, visible.maxY - margin - size.height))
        return CGPoint(x: x, y: y)
    }
}

/// The keys in use for the popups (`AppSettings.popupKeys`, Settings › Shortcuts), read by the key monitor
/// below, the key guard and the keycaps on the card, bubble and island.
extension PopupKeyMap {
    @MainActor static var current = PopupKeyMap.default {
        didSet { KeyGuard.shared.keyMap = current }
    }

    /// The keycap text of an action: "⏎", "⇧⏎", "⇥".
    func glyph(_ action: PopupAction) -> String { self[action].display }
}

/// The review keys of a popup window (card, bubble or island, §5.4, §5.10), as set in Settings › Shortcuts
/// (`PopupKeyMap`; default ⏎ apply all · ⇧⏎ apply this · ⇥ ignore · ← ↑ previous · → ↓ next · Esc close). A
/// local monitor, so it sees keys only while the popup is key. Any other key passes through, or goes to
/// `forward` when it is set (the island
/// stays key through a review and hands typing and ⌘Z on to the target app; the card and bubble close on the
/// first such key and hand it on).
@MainActor
final class PopupKeys {
    var onApplyAll: (() -> Void)?
    var onApplyOne: (() -> Void)?
    var onIgnore: (() -> Void)?
    var onMuteRule: (() -> Void)?
    var onMuteCategory: (() -> Void)?
    var onAddToDictionary: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onClose: (() -> Void)?
    /// A click on the green update badge (§8.10 "Popup badge"); no key reaches it.
    var onUpdate: (() -> Void)?
    /// A click on a pending progress dot: jump to that fix (an index into the session's fixes).
    var onSelect: ((Int) -> Void)?
    /// Receives the key-down and key-up events this handler doesn't use, instead of the popup window.
    var forward: ((NSEvent) -> Void)?

    private var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Starts handling keys aimed at `window` (a window number).
    func install(for window: @escaping () -> Int) {
        remove()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.windowNumber == window() else { return false }
                if event.type == .keyUp {
                    guard let forward = self.forward, !Self.isReviewKey(event) else { return false }
                    forward(event)
                    return true
                }
                if self.handle(key: Int(event.keyCode), flags: event.modifierFlags) { return true }
                guard let forward = self.forward else { return false }
                forward(event)
                return true
            }
            return handled ? nil : event
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func isReviewKey(_ event: NSEvent) -> Bool {
        PopupKeyMap.current.isPopupKey(UInt32(event.keyCode))
    }

    private func handle(key: Int, flags: NSEvent.ModifierFlags) -> Bool {
        let mods = Shortcut.carbonModifiers(flags.intersection(.deviceIndependentFlagsMask))
        guard let action = PopupKeyMap.current.action(keyCode: UInt32(key), modifiers: mods) else { return false }
        switch action {
        case .applyAll: onApplyAll?()
        case .applyOne: onApplyOne?()
        case .ignore: onIgnore?()
        case .previous: onPrevious?()
        case .next: onNext?()
        case .close: onClose?()
        }
        return true
    }
}

/// VoiceOver announcements from the popups (design_code.md §11). Grammar's panels never take the focus
/// from the user's app, so VoiceOver wouldn't read them by itself; each popup says what it shows when it opens
/// or moves to another fix. Posting costs nothing when VoiceOver is off.
@MainActor
final class Announcer {
    private var last: String?

    /// "{Category}: {original} to {replacement}. {n} of {N}." A deletion says "remove {original}", an
    /// insertion "add {replacement}".
    static func fixText(category: FixCategory, swap: FixSwap, position: Int, pending: Int) -> String {
        let change: String
        if swap.new.isEmpty {
            change = String(localized: "remove \(swap.old)")
        } else if swap.old.isEmpty {
            change = String(localized: "add \(swap.new)")
        } else {
            change = String(localized: "\(swap.old) to \(swap.new)")
        }
        return String(localized: "\(category.title): \(change). \(position) of \(pending).")
    }

    /// A toast or island message: "No mistakes found." or "5 fixes applied · 1 kept. Command Z undoes".
    static func messageText(title: String, detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return title }
        let spokenDetail = detail.replacingOccurrences(of: "⌘Z", with: String(localized: "Command Z"))
        return title + (title.hasSuffix(".") ? " " : ". ") + spokenDetail
    }

    /// Announces `text` unless it is what this popup said last (the same fix shown again after a relayout).
    func announce(_ text: String, from window: NSWindow) {
        guard text != last else { return }
        last = text
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// The popup closed: its next opening is announced even when it shows the same fix.
    func reset() { last = nil }
}
