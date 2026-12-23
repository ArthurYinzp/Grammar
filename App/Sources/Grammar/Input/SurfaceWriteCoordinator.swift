import AppKit
import GrammarCore

/// Shared safe-write coordinator used by `ReviewController`, `ParagraphActionsController`, and `InsightsController`.
/// Centralizes `KeyGuard` protection, `Clipboard` lease management, off-screen window synchronization before paste
/// fallbacks, and `ActiveSurfaceHub` own-write suppression.
@MainActor
enum SurfaceWriteCoordinator {
    /// Sleeps briefly in small slices without pumping `RunLoop.main` (which could re-enter `cancel()` or `syncLive()`
    /// mid-write while `KeyGuard` and `Clipboard` leases are active). Keeps `KeyGuard` alive and stays responsive to Esc.
    @discardableResult
    static func sleepKeepingGuardAlive(until deadline: Date, slice: TimeInterval = 0.02,
                                       stopOnEsc: Bool = false) -> Bool {
        KeyGuard.shared.touch()
        while Date() < deadline {
            if stopOnEsc, KeyGuard.shared.stopRequested { return true }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(remaining, slice))
            KeyGuard.shared.touch()
        }
        return stopOnEsc && KeyGuard.shared.stopRequested
    }

    /// Waits until the window server no longer shows `windows` on screen so keystrokes reach the target app,
    /// not a Grammar panel.
    static func waitUntilOffScreen(_ windows: [Int]) {
        guard !windows.isEmpty else { return }
        CATransaction.flush()
        let deadline = Date().addingTimeInterval(0.15)
        let ours = Set(windows)
        while Date() < deadline {
            let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? Int }
            if ours.isDisjoint(with: onScreen) { return }
            _ = sleepKeepingGuardAlive(until: min(deadline, Date().addingTimeInterval(0.005)), slice: 0.005)
        }
    }

    /// The verified write itself. The caller holds the `KeyGuard` and `Clipboard` leases, for one write or a whole
    /// Apply all; this keeps the guard alive. `hideWindowsForPaste` runs only when the app takes no other write than a
    /// paste: the windows it returns must be off the screen before ⌘V, or the keystroke would reach them.
    static func write(
        in surface: TextSurface,
        pid: pid_t,
        range: NSRange,
        original: String,
        replacement: String,
        expected: String,
        pasteOnly: Bool,
        hideWindowsForPaste: () -> [Int]
    ) -> WriteOutcome {
        surface.replace(
            pid: pid,
            range: range,
            original: original,
            replacement: replacement,
            expected: expected,
            pasteOnly: pasteOnly,
            beforeKeystroke: {
                KeyGuard.shared.touch()
                waitUntilOffScreen(hideWindowsForPaste())
            },
            heartbeat: { KeyGuard.shared.touch() }
        )
    }

    /// Executes a single verified replacement inside `KeyGuard` + `Clipboard` leases, hiding any overlapping windows
    /// when a paste fallback runs and optionally recording own-write suppression on `surfaceHub`.
    static func replace(
        in surface: TextSurface,
        pid: pid_t,
        range: NSRange,
        original: String,
        replacement: String,
        expected: String,
        pasteOnly: Bool = false,
        surfaceHub: ActiveSurfaceHub? = nil,
        hideWindowsForPaste: () -> [Int] = { [] }
    ) -> WriteOutcome {
        let outcome = KeyGuard.shared.holding {
            Clipboard.shared.holding {
                write(in: surface, pid: pid, range: range, original: original, replacement: replacement,
                      expected: expected, pasteOnly: pasteOnly, hideWindowsForPaste: hideWindowsForPaste)
            }
        }
        if outcome.isWritten, let surfaceHub {
            let expectedAfterWrite = (expected as NSString).replacingCharacters(in: range, with: replacement)
            surfaceHub.noteOwnWrite(pid: pid, element: surface.anchor, surface: surface, expectedText: expectedAfterWrite)
        }
        return outcome
    }
}
