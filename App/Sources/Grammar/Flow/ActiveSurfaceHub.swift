import AppKit
import ApplicationServices

/// One Accessibility focus observer shared by the automatic checker and the paragraph gutter. Captures one
/// immutable text/selection snapshot per focus or edit event and broadcasts it with a monotonic generation.
@MainActor
final class ActiveSurfaceHub {
    /// Immutable text and selection snapshot shared across subscribers for one focus/edit event.
    struct Snapshot {
        let generation: UInt64
        let element: AXUIElement
        let surface: TextSurface
        let pid: pid_t
        let text: String?
        let selection: NSRange?
    }

    private struct PendingWebCaret {
        let element: AXUIElement
        let pid: pid_t
        let work: DispatchWorkItem
    }

    private struct OwnWriteSuppression {
        let pid: pid_t
        let element: AXUIElement
        weak var surface: TextSurface?
        let expectedText: String
        let expiresAt: Date
    }

    private static let webCaretDebounce: TimeInterval = 0.1
    private static let ownWriteSuppressionWindow: TimeInterval = 1.5

    private let settings: AppSettings
    private let tracker = FocusTracker()
    private var automaticEnabled = false
    private var gutterEnabled = false
    private var generation: UInt64 = 0
    private(set) var currentSnapshot: Snapshot?
    private var pendingWebCaret: PendingWebCaret?
    private var ownWriteSuppression: OwnWriteSuppression?
    private var snapshotFocusHandlers: [(Snapshot?, AXUIElement?, pid_t) -> Void] = []
    private var snapshotEditHandlers: [(Snapshot, Bool) -> Void] = []

    init(settings: AppSettings) {
        self.settings = settings
        tracker.onFocus = { [weak self] element, pid in
            self?.handleFocus(element, pid: pid)
        }
        tracker.onEdit = { [weak self] element, pid, caretOnly in
            self?.handleEdit(element, pid: pid, caretOnly: caretOnly)
        }
        tracker.shouldFollow = { [weak self] app in
            guard let self else { return false }
            let id = app.bundleIdentifier
            let automatic = self.automaticEnabled && self.settings.autoCheckAllowed(id)
            let gutter = self.gutterEnabled && self.settings.paragraphBar
                && self.settings.appMode(id).allowsAutoCheck
            return automatic || gutter
        }
    }

    func addSnapshotFocusHandler(_ handler: @escaping (Snapshot?, AXUIElement?, pid_t) -> Void) {
        snapshotFocusHandlers.append(handler)
    }

    func addSnapshotEditHandler(_ handler: @escaping (Snapshot, Bool) -> Void) {
        snapshotEditHandlers.append(handler)
    }

    /// Records the expected field text right after Grammar writes a fix so delayed AX notifications from that
    /// own write do not trigger an automatic check. Scoped to the written element/surface and cleared immediately
    /// as soon as text differs (real typing) or focus moves to another field.
    func noteOwnWrite(pid: pid_t, element: AXUIElement, surface: TextSurface, expectedText: String) {
        ownWriteSuppression = OwnWriteSuppression(
            pid: pid,
            element: element,
            surface: surface,
            expectedText: expectedText,
            expiresAt: Date().addingTimeInterval(Self.ownWriteSuppressionWindow)
        )
    }

    func shouldSuppressOwnWrite(pid: pid_t, element: AXUIElement, text: String?) -> Bool {
        guard let suppression = ownWriteSuppression else { return false }
        if Date() > suppression.expiresAt {
            ownWriteSuppression = nil
            return false
        }
        guard suppression.pid == pid else { return false }
        let sameField = CFEqual(suppression.element, element) || (suppression.surface?.owns(element) == true)
        guard sameField else {
            // Focus moved to a different field in the same app: never suppress it.
            ownWriteSuppression = nil
            return false
        }
        guard let text, text == suppression.expectedText else {
            // Text changed to something else: the user typed or moved on; stop suppressing.
            ownWriteSuppression = nil
            return false
        }
        return true
    }

    func setAutomatic(_ on: Bool) {
        guard automaticEnabled != on else { return }
        automaticEnabled = on
        apply()
    }

    func setGutter(_ on: Bool) {
        guard gutterEnabled != on else { return }
        gutterEnabled = on
        apply()
    }

    func retarget() {
        cancelPendingWebCaret()
        if tracker.isRunning { tracker.retarget() } else { apply() }
    }

    func isFocused(_ element: AXUIElement) -> Bool {
        tracker.isFocused(element)
    }

    /// Captures a fresh snapshot for `surface` outside a focus/edit event (e.g., resuming after a review or
    /// handling an explicit hotkey) without consumers issuing their own AX reads.
    func capture(element: AXUIElement, surface: TextSurface, pid: pid_t,
                 text preloadedText: String? = nil) -> Snapshot {
        cancelPendingWebCaret()
        let snapshot = makeSnapshot(element: element, surface: surface, pid: pid, preloadedText: preloadedText)
        if currentSnapshot == nil
            || (currentSnapshot?.pid == pid && currentSnapshot?.surface.owns(element) == true) {
            currentSnapshot = snapshot
        }
        return snapshot
    }

    /// Captures a snapshot if `element` is a non-secure editable text area, reusing the active surface when owned.
    func captureIfEditable(element: AXUIElement?, pid: pid_t) -> Snapshot? {
        guard let element, !AX.isSecureField(element), SurfaceResolver.isCheckableElement(element) else { return nil }
        let surface: TextSurface
        if let current = currentSnapshot, current.pid == pid, current.surface.owns(element) {
            surface = current.surface
        } else {
            surface = SurfaceResolver.surface(for: element, pid: pid)
        }
        let snapshot = makeSnapshot(element: element, surface: surface, pid: pid)
        currentSnapshot = snapshot
        return snapshot
    }

    private func handleFocus(_ element: AXUIElement?, pid: pid_t) {
        cancelPendingWebCaret()
        let snapshot = captureIfEditable(element: element, pid: pid)
        currentSnapshot = snapshot
        snapshotFocusHandlers.forEach { $0(snapshot, element, pid) }
    }

    private func handleEdit(_ element: AXUIElement, pid: pid_t, caretOnly: Bool) {
        if caretOnly && !tracker.canReuseTextOnCaretChange(for: element) {
            scheduleDebouncedWebCaret(element: element, pid: pid)
            return
        }
        cancelPendingWebCaret()
        guard let snapshot = captureForEdit(element: element, pid: pid, caretOnly: caretOnly) else {
            return
        }
        currentSnapshot = snapshot
        snapshotEditHandlers.forEach { $0(snapshot, caretOnly) }
    }

    private func scheduleDebouncedWebCaret(element: AXUIElement, pid: pid_t) {
        pendingWebCaret?.work.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let pending = self.pendingWebCaret,
                  pending.pid == pid,
                  CFEqual(pending.element, element) else { return }
            self.pendingWebCaret = nil
            self.flushDebouncedWebCaret(element: element, pid: pid)
        }
        pendingWebCaret = PendingWebCaret(element: element, pid: pid, work: item)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.webCaretDebounce, execute: item)
    }

    private func flushDebouncedWebCaret(element: AXUIElement, pid: pid_t) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !AX.isSecureField(element) else { return }
        let surface: TextSurface
        let previousText: String?
        if let current = currentSnapshot, current.pid == pid, current.surface.owns(element) {
            surface = current.surface
            previousText = current.text
        } else {
            guard SurfaceResolver.isCheckableElement(element) else { return }
            surface = SurfaceResolver.surface(for: element, pid: pid)
            previousText = currentSnapshot?.pid == pid ? currentSnapshot?.text : nil
        }
        let snapshot = makeSnapshot(element: element, surface: surface, pid: pid)
        currentSnapshot = snapshot
        let textChanged = snapshot.text != previousText
        snapshotEditHandlers.forEach { $0(snapshot, !textChanged) }
    }

    private func cancelPendingWebCaret() {
        pendingWebCaret?.work.cancel()
        pendingWebCaret = nil
    }

    private func captureForEdit(element: AXUIElement, pid: pid_t, caretOnly: Bool) -> Snapshot? {
        guard !AX.isSecureField(element) else { return nil }
        if let current = currentSnapshot, current.pid == pid, current.surface.owns(element) {
            // Reusing cached text on caret-only events is only safe for native controls that report edits via
            // kAXValueChangedNotification. Editable web areas often report typing only via
            // kAXSelectedTextChangedNotification, so their text must be re-read.
            if caretOnly && tracker.canReuseTextOnCaretChange(for: element) {
                return makeSnapshot(element: element, surface: current.surface, pid: pid,
                                    preloadedText: current.text, reuseText: true)
            }
            return makeSnapshot(element: element, surface: current.surface, pid: pid)
        }
        guard SurfaceResolver.isCheckableElement(element) else { return nil }
        let surface = SurfaceResolver.surface(for: element, pid: pid)
        return makeSnapshot(element: element, surface: surface, pid: pid)
    }

    private func makeSnapshot(element: AXUIElement, surface: TextSurface, pid: pid_t,
                              preloadedText: String? = nil, reuseText: Bool = false) -> Snapshot {
        generation &+= 1
        let readable = !AX.secureInputIsOn && !surface.isSecure
        let text: String? = readable ? (reuseText ? preloadedText : (preloadedText ?? surface.text())) : nil
        let selection = readable ? surface.selection() : nil
        return Snapshot(generation: generation, element: element, surface: surface,
                        pid: pid, text: text, selection: selection)
    }

    private func apply() {
        let shouldRun = automaticEnabled || gutterEnabled
        tracker.observesCaret = gutterEnabled
        guard shouldRun else {
            cancelPendingWebCaret()
            tracker.stop()
            currentSnapshot = nil
            ownWriteSuppression = nil
            return
        }
        if tracker.isRunning {
            tracker.retarget()
        } else {
            tracker.start()
        }
    }
}