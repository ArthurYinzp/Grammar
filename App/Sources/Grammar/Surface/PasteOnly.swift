import AppKit
import ApplicationServices
import GrammarCore

/// Field kinds that ignore the Accessibility write and take only the paste (`PasteOnlyFields` in Core), learned
/// while Grammar runs so the 1 s wait for the Accessibility write is paid once per kind, not on every Apply.
/// A process that quits is forgotten.
enum PasteOnly {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var fields = PasteOnlyFields()

    static func kind(of el: AXUIElement, pid: pid_t) -> PasteOnlyFields.Kind {
        PasteOnlyFields.Kind(pid: pid, role: AX.string(el, kAXRoleAttribute) ?? "?",
                             classes: AX.copy(el, "AXDOMClassList") as? [String] ?? [])
    }

    static func contains(_ kind: PasteOnlyFields.Kind) -> Bool {
        lock.withLock { fields.contains(kind) }
    }

    /// Called after a paste fallback ran (the field was proven unchanged first).
    static func record(_ kind: PasteOnlyFields.Kind, triedAccessibility: Bool, pasted: Bool) -> Bool {
        let learned = lock.withLock {
            fields.record(kind, triedAccessibility: triedAccessibility, fieldUnchanged: true, pasted: pasted)
        }
        if learned {
            SurfaceProcessCleanup.register("PasteOnly") { pid in
                lock.withLock { fields.forget(pid: pid) }
            }
        }
        return learned
    }

    static func forget(_ kind: PasteOnlyFields.Kind) {
        lock.withLock { fields.forget(kind) }
    }
}
