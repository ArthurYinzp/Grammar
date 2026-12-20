import AppKit
import ApplicationServices
import GrammarCore

enum PasteOnly {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var fields = PasteOnlyFields()
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    static func kind(of el: AXUIElement, pid: pid_t) -> PasteOnlyFields.Kind {
        PasteOnlyFields.Kind(pid: pid, role: AX.string(el, kAXRoleAttribute) ?? "?",
                             classes: AX.copy(el, "AXDOMClassList") as? [String] ?? [])
    }

    static func contains(_ kind: PasteOnlyFields.Kind) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return fields.contains(kind)
    }

    /// Called after a paste fallback ran (the field was proven unchanged first).
    static func record(_ kind: PasteOnlyFields.Kind, triedAccessibility: Bool, pasted: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let learned = fields.record(kind, triedAccessibility: triedAccessibility, fieldUnchanged: true, pasted: pasted)
        if learned, observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                lock.lock()
                fields.forget(pid: app.processIdentifier)
                lock.unlock()
            }
        }
        return learned
    }

    static func forget(_ kind: PasteOnlyFields.Kind) {
        lock.lock()
        fields.forget(kind)
        lock.unlock()
    }
}

/// The clipboard around the paste fallback: the user's clipboard is saved right before Grammar's first paste and
/// goes back once the apply ends, a moment later so the app has read ⌘V (`ClipboardLease`, unit-tested). An apply
/// holds it like the key guard (`holding`, or `begin` / `end` paired by `defer`), so every way out of an apply
/// restores. Whatever the user copies meanwhile wins. Main thread only.
///
/// Grammar's pasted text is marked transient (nspasteboard.org), so clipboard managers leave it out of their
/// history; the restored contents carry the same mark, so they don't appear there a second time.
