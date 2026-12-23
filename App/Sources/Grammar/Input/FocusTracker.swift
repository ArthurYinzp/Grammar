import AppKit
import ApplicationServices
import Carbon
import GrammarCore

/// Follows the focused element of the frontmost app while checking as you type is on (Milestone B, PLAN.md §2
/// "FocusTracker"), so a field gets checked after a typing pause without the hotkey.
///
/// - `NSWorkspace` app activation: the tracker moves to the new frontmost app.
/// - `AXObserver` on that app: `kAXFocusedUIElementChangedNotification` (focus moved), and on the focused
///   element `kAXValueChangedNotification` (the user typed). An editable web area (Mail compose) may not post
///   value changes while the user types, so its `kAXSelectedTextChangedNotification` (the caret moved) counts
///   too; `onEdit` says which one came.
///
/// It reads no text and decides nothing; `AutomaticCheck` decides whether a field is checked. Grammar's own
/// windows are skipped (the tracker stays on the last other app). Only notifications are used: no global key
/// monitor while no review is up.
@MainActor
final class FocusTracker {
    /// Focus moved to `element` in app `pid` (nil: nothing focused, or no app to follow).
    var onFocus: ((AXUIElement?, pid_t) -> Void)?
    /// The focused element's value changed (typing, paste, undo, or a write by Grammar). `caretOnly`: only
    /// the caret moved (editable web areas), so the text may be the same as before.
    var onEdit: ((AXUIElement, pid_t, _ caretOnly: Bool) -> Void)?
    /// Whether to follow an app at all. Apps it refuses (paused, Off, terminals, code editors) get no observer
    /// and no accessibility switches, and nothing in them is read.
    var shouldFollow: ((NSRunningApplication) -> Bool)?

    /// Report caret moves (`onEdit`, `caretOnly`) for every element, not only for editable web areas. Set before
    /// `start`.
    var observesCaret = false

    /// What the tracker asks of the system; tests put their own answers here.
    struct System {
        var isTrusted: () -> Bool = { AccessibilityAccess.isTrusted(prompt: false) }
        var frontmostApp: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
        var subscribe: (AXObserver, AXUIElement, String, UnsafeMutableRawPointer) -> AXError = {
            AXObserverAddNotification($0, $1, $2 as CFString, $3)
        }
    }

    private let system: System

    private(set) var pid: pid_t?
    private(set) var element: AXUIElement?
    /// Child iframe host observed alongside `element` for read-only marker web editors (`MarkerEditor`).
    private var auxiliaryElement: AXUIElement?
    /// `element` is also observed for caret moves (an editable web area, marker editor, or `observesCaret`).
    private var caretObserved = false
    /// `element` is a web area whose caret notifications may reflect actual text edits, so callers
    /// must re-read text rather than reusing a previous snapshot.
    private var caretMayChangeText = false
    private var observer: AXObserver?
    private var appElement: AXUIElement?
    private var activation: NSObjectProtocol?
    /// The next try to observe an app that couldn't answer yet.
    private var subscribeRetry: DispatchWorkItem?
    /// Tries come after 0.25, 0.5, 1 … s, the last one after this long (about 30 s in all).
    private static let lastSubscribeDelay: TimeInterval = 16
    /// A second look at the focused element shortly after a focus notification.
    private var settle: DispatchWorkItem?
    /// While nothing, or something other than a text area, is focused right after a text area was: looks again every
    /// 0.5 s (up to 5 min). Electron reports no focused element while one of Grammar's panels is key, and posts
    /// no focus change when the same field gets the keys back; TextEdit posts none when a sheet closes. Without this
    /// the field would stay unwatched until the user clicked elsewhere.
    private var refocusTimer: Timer?
    private var refocusUntil: Date?
    private var refocusDelay: TimeInterval = 0.5
    private(set) var isRunning = false

    /// AX calls into the tracked app time out after this (default 6 s): a hung app must not freeze Grammar.
    private static let messagingTimeout: Float = 1

    init(system: System = System()) {
        self.system = system
    }

    deinit {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        settle?.cancel()
        subscribeRetry?.cancel()
        refocusTimer?.invalidate()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.follow(app) }
        }
        follow(system.frontmostApp())
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        detach()
    }

    /// Follows the frontmost app again: the rules in `shouldFollow` changed, or Accessibility was just granted.
    func retarget() {
        guard isRunning else { return }
        detach(report: true)
        follow(system.frontmostApp())
    }

    /// The tracked app's focused element is `el`, asked through the app element with the short timeout.
    func isFocused(_ el: AXUIElement) -> Bool {
        guard let f = focusedElement() else { return false }
        return CFEqual(f, el)
    }

    /// Whether a `caretOnly` edit event (`kAXSelectedTextChangedNotification`) on `el` can safely reuse
    /// previously captured text without re-reading from AX.
    ///
    /// Native text controls post `kAXValueChangedNotification` on edits, keeping caret-only events low-cost.
    /// Editable web areas (Chromium/Electron/WebKit contenteditable) often omit value-change notifications while
    /// typing, so their text must be re-read on caret events.
    func canReuseTextOnCaretChange(for el: AXUIElement) -> Bool {
        if let element, CFEqual(el, element) {
            return !caretMayChangeText
        }
        return !AX.isEditableWebArea(el) && !MarkerEditorStrategy.canRecognize(el)
    }

    // MARK: App

    private func follow(_ app: NSRunningApplication?) {
        guard isRunning, let app, app.processIdentifier != getpid() else { return }
        if app.processIdentifier == pid, observer != nil { return }
        detach(report: true)
        guard system.isTrusted(), shouldFollow?(app) ?? true else { return }
        let pid = app.processIdentifier
        // Electron and Chromium keep their accessibility tree off until asked (as for the hotkey check).
        AX.prepare(app: app)
        var obs: AXObserver?
        guard AXObserverCreate(pid, { _, el, name, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue()
            let n = name as String
            MainActor.assumeIsolated { tracker.handle(n, from: el) }
        }, &obs) == .success, let obs else {
            Log.write("focus: can't observe \(app.bundleIdentifier ?? "pid \(pid)") (AXObserverCreate failed)")
            return
        }
        self.pid = pid
        observer = obs
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, Self.messagingTimeout)
        appElement = appEl
        subscribe(to: appEl)
        focusChanged()
    }

    /// Asks for the app's focus changes. An app comes to the front before it has finished launching and can't
    /// answer yet; without another try it would stay unwatched until the user switched away and back.
    private func subscribe(to app: AXUIElement, retryAfter delay: TimeInterval = 0.25) {
        if add(app, kAXFocusedUIElementChangedNotification) { return }
        guard delay <= Self.lastSubscribeDelay else {
            Log.write("focus: no focus changes from pid \(pid ?? 0); it is watched again when it next comes to the front")
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.appElement != nil else { return }
            self.subscribe(to: app, retryAfter: delay * 2)
            self.focusChanged()
        }
        subscribeRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Stops following the app. `report`: tell the delegate nothing is focused any more (when something was).
    private func detach(report: Bool = false) {
        let had = pid.map { ($0, element != nil) }
        if let observer {
            if let appElement { AXObserverRemoveNotification(observer, appElement, kAXFocusedUIElementChangedNotification as CFString) }
            if let element { removeElementNotifications(observer, element) }
            if let auxiliaryElement { removeElementNotifications(observer, auxiliaryElement) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        settle?.cancel()
        settle = nil
        subscribeRetry?.cancel()
        subscribeRetry = nil
        stopRefocus()
        appElement = nil
        element = nil
        auxiliaryElement = nil
        caretObserved = false
        caretMayChangeText = false
        pid = nil
        if report, let (oldPid, hadElement) = had, hadElement { onFocus?(nil, oldPid) }
    }

    /// The app's focused element, through the app element (1 s timeout). Nil when nothing is focused.
    private func focusedElement() -> AXUIElement? {
        guard let appElement, let v = AX.copy(appElement, kAXFocusedUIElementAttribute),
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    // MARK: Element

    private func handle(_ name: String, from el: AXUIElement) {
        switch name {
        case kAXFocusedUIElementChangedNotification:
            // The notification names the new element; the app's `AXFocusedUIElement` can still report the old
            // one at this moment (TextEdit opening a window), so ask again once things settled.
            focusChanged(to: el)
            settle?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.focusChanged() }
            settle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        case kAXValueChangedNotification, kAXSelectedTextChangedNotification:
            guard let element, let pid,
                  CFEqual(el, element) || (auxiliaryElement.map { CFEqual(el, $0) } ?? false) else { return }
            onEdit?(element, pid, name == kAXSelectedTextChangedNotification)
        default:
            break
        }
    }

    /// Moves the value observer to the element that has focus now (`candidate`, from the notification, or the
    /// app's answer), and reports it.
    private func focusChanged(to candidate: AXUIElement? = nil) {
        guard let pid else { return }
        var owner: pid_t = 0
        let named = candidate.flatMap { el -> AXUIElement? in
            AXUIElementGetPid(el, &owner) == .success && owner == pid ? el : nil
        }
        // Nothing is looked at while Secure Input is on (a password field somewhere), and a secure field is
        // never observed.
        let focused = IsSecureEventInputEnabled() ? nil
            : (named ?? focusedElement()).flatMap { AX.isSecureField($0) ? nil : $0 }
        if let focused, let element, CFEqual(focused, element) { return }
        if focused == nil && element == nil { return }
        // A canvas that hides its document until asked (Pages, `CanvasWake`): ask once, then look again. The app
        // posts no focus change when its text element appears.
        // Word takes seconds, so the refocus timer goes on looking.
        let dormant = focused.map(CanvasWake.isDormant) ?? false
        if dormant, let focused, CanvasWake.nudge(focused, pid: pid) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.focusChanged() }
        }
        // Left a text area for nothing, or for something that isn't one (a sheet's field: TextEdit's ⌘K link
        // sheet): look again until a text area has focus. TextEdit posts no focus change when the sheet closes and
        // the document gets the keys back (2026-11-16).
        if focused.map(SurfaceResolver.isCheckableElement) ?? false {
            stopRefocus()
        } else if dormant {
            startRefocus(for: 20)
        } else if element.map(SurfaceResolver.isCheckableElement) ?? false {
            startRefocus()
        }
        if let observer {
            if let element { removeElementNotifications(observer, element) }
            if let auxiliaryElement { removeElementNotifications(observer, auxiliaryElement) }
        }
        element = focused
        auxiliaryElement = nil
        caretObserved = false
        caretMayChangeText = false
        if let focused {
            AXUIElementSetMessagingTimeout(focused, Self.messagingTimeout)
            add(focused, kAXValueChangedNotification)
            // Always evaluate web-area capability (even when `observesCaret` is true) so `caretMayChangeText`
            // stays accurate without extra AX queries on every caret move. Also recognise read-only marker editors
            // (Proton Docs / Lexical) whose typing arrives via `AXSelectedTextChanged` (sometimes on a child frame).
            let editableWeb = AX.isEditableWebArea(focused)
            let markerEditor = !editableWeb && AX.string(focused, kAXRoleAttribute) == MarkerEditorShape.webAreaRole
                ? MarkerEditor.find(from: focused) : nil
            let isWebArea = editableWeb || markerEditor != nil
            caretMayChangeText = isWebArea
            if observesCaret || isWebArea {
                caretObserved = true
                add(focused, kAXSelectedTextChangedNotification)
            }
            if let host = markerEditor?.host, !CFEqual(host, focused) {
                auxiliaryElement = host
                AXUIElementSetMessagingTimeout(host, Self.messagingTimeout)
                add(host, kAXValueChangedNotification)
                add(host, kAXSelectedTextChangedNotification)
            }
        }
        onFocus?(focused, pid)
    }

    private func startRefocus(for seconds: TimeInterval = 300) {
        refocusUntil = max(refocusUntil ?? .distantPast, Date().addingTimeInterval(seconds))
        guard refocusTimer == nil else { return }
        refocusDelay = 0.5
        scheduleRefocus()
    }

    /// One-shot probes with exponential backoff (0.5 → 1 → 2 → 4 → 5 s) instead of four wakeups a second.
    private func scheduleRefocus() {
        refocusTimer?.invalidate()
        refocusTimer = Timer.scheduledTimer(withTimeInterval: refocusDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refocusTick() }
        }
    }

    private func refocusTick() {
        refocusTimer = nil
        guard let until = refocusUntil else { return }
        if Date() > until { stopRefocus(); return }
        if let el = element, SurfaceResolver.isCheckableElement(el) { stopRefocus(); return }
        // Still an empty canvas: ask again (`CanvasWake` limits how often).
        if let el = element, let pid = pid { CanvasWake.nudge(el, pid: pid) }
        focusChanged()
        if refocusUntil != nil, refocusTimer == nil {
            refocusDelay = min(5, refocusDelay * 2)
            scheduleRefocus()
        }
    }

    private func stopRefocus() {
        refocusTimer?.invalidate()
        refocusTimer = nil
        refocusUntil = nil
        refocusDelay = 0.5
    }

    private func removeElementNotifications(_ observer: AXObserver, _ el: AXUIElement) {
        AXObserverRemoveNotification(observer, el, kAXValueChangedNotification as CFString)
        if caretObserved { AXObserverRemoveNotification(observer, el, kAXSelectedTextChangedNotification as CFString) }
    }

    @discardableResult
    private func add(_ el: AXUIElement, _ name: String) -> Bool {
        guard let observer else { return false }
        let error = system.subscribe(observer, el, name, Unmanaged.passUnretained(self).toOpaque())
        return error == .success || error == .notificationAlreadyRegistered
    }
}
