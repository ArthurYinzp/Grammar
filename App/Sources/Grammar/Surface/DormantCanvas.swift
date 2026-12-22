import AppKit
import ApplicationServices
import GrammarCore

/// AppKit apps that draw their document on a canvas and build its accessibility tree only once an assistive app
/// asks for it. Until then the focused element is the canvas's scroll area, holding nothing but its scroll bars, so
/// there is no text to read (Pages, probed 2026-11-23: a cold Pages reports `AXScrollArea` with two `AXScrollBar`
/// children; setting `AXEnhancedUserInterface` on the app gives `AXLayoutArea` › `AXPage` › `AXTextArea "Body"` at
/// once, and the tree stays for every document until the app quits; `AXManualAccessibility` is unsupported there).
///
/// Microsoft Word does the same with its pages (probed 2026-12-15): focus sits on a split group around an empty layout
/// area until the app is asked.
///
/// Recognised by the tree's shape, not the app (`CanvasShape`). Each
/// request is repeated at most every `askAgain` seconds, because Word builds the tree per document window and lets go of it
/// again: an app whose empty canvas is really empty costs one set attribute now and then and, on the hotkey path, a wait.
enum CanvasWake {
    private static let lock = NSLock()
    /// When each app was last asked.
    nonisolated(unsafe) private static var asked: [pid_t: Date] = [:]
    private static let askAgain: TimeInterval = 5
    /// How long after the request the hotkey path waits for the app to report its text element. Pages answers at once,
    /// Word takes 2 to 3.2 s (probed 2026-12-15).
    private static func wait(_ el: AXUIElement) -> TimeInterval {
        AX.string(el, kAXRoleAttribute) == kAXScrollAreaRole as String ? 0.5 : 3.5
    }

    private struct Node: CanvasShape.Node {
        let el: AXUIElement
        var role: String { AX.string(el, kAXRoleAttribute) ?? "" }
        var children: [Node] { ((AX.copy(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(Node.init) }
    }

    /// `el` has keyboard focus itself and is a canvas whose content isn't exposed. (Finder's preview pane has the same
    /// shape as Pages, probed 2026-11-23, but never focus.)
    static func isDormant(_ el: AXUIElement) -> Bool {
        AX.copy(el, kAXFocusedAttribute) as? Bool == true && CanvasShape.isDormant(Node(el: el))
    }

    /// Asks the app for its full tree. True when this call sent the request (the caller may then
    /// look at the focus again); false when `el` isn't dormant or the app was asked a moment ago.
    @discardableResult
    static func nudge(_ el: AXUIElement, pid: pid_t) -> Bool {
        guard isDormant(el) else { return false }
        lock.lock()
        let due = asked[pid].map { Date().timeIntervalSince($0) > askAgain } ?? true
        if due {
            if asked.count > 64 { asked = [:] }
            asked[pid] = Date()
        }
        lock.unlock()
        guard due else { return false }
        SurfaceProcessCleanup.register("CanvasWake") { terminated in
            lock.withLock { asked[terminated] = nil }
        }
        // AppKit answers "not implemented" (-25208) but turns its accessibility tree on all the same.
        let result = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                                  "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        Log.write("canvas: the focused canvas exposes no content, asked the app for its tree (\(result.rawValue))")
        return true
    }

    /// Wakes the app (`nudge`) and waits for the element that has focus after it: until `wait` after the request (the
    /// automatic check may have sent it a moment before the hotkey), and a short look in any case. Nil when `el` isn't
    /// dormant or focus still sits on an empty canvas.
    static func wake(_ el: AXUIElement, pid: pid_t) -> AXUIElement? {
        guard isDormant(el) else { return nil }
        let first = nudge(el, pid: pid)
        lock.lock()
        let since = asked[pid] ?? Date()
        lock.unlock()
        let deadline = max(Date().addingTimeInterval(0.15), since.addingTimeInterval(wait(el)))
        repeat {
            if let f = AX.focusedElement(pid: pid), !CFEqual(f, el), AX.isEditableTextArea(f) {
                Log.write("canvas: focus is now \(AX.string(f, kAXRoleAttribute) ?? "unknown")")
                return f
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        if first { Log.write("canvas: no text element after waking") }
        return nil
    }
}

/// A focused canvas that hides its document until asked (`CanvasWake`): wakes the app and resolves
/// the element that has focus then, with the other strategies (Pages' body is a plain `AXTextArea`).
struct DormantCanvasStrategy: SurfaceStrategy {
    var name: String { "dormant canvas" }

    func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface? {
        guard let woken = CanvasWake.wake(focused, pid: pid) else { return nil }
        return SurfaceResolver.surface(for: woken, pid: pid)
    }
}
