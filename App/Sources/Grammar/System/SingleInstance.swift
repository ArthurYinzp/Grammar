import AppKit

/// Only one Grammar runs at a time; the copy launched last takes over.
///
/// A second copy starts when the app is replaced on disk while it runs (a new version dragged from the DMG over
/// the running one, then opened): Launch Services sees a new bundle and launches it beside the old process.
/// Both then watch the same fields, both underline and both may write a fix, while the old one keeps the check
/// shortcut (the new one's `RegisterEventHotKey` fails). So at launch, before settings or the hotkey are touched,
/// every other running copy with this bundle ID is asked to quit and is force-quit if it hasn't gone after
/// `timeout`.
///
/// Runs only in the bundled app: a bare debug binary (`swift run`, the demo flags) has no bundle ID and never
/// quits the installed app.
enum SingleInstance {
    @MainActor
    static func takeOver(timeout: TimeInterval = 5) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != me && $0.processIdentifier > 0 }
        guard !others.isEmpty else { return }

        let pids = others.map(\.processIdentifier)
        Log.write("launch: another copy is running (pid \(pids.map(String.init).joined(separator: ", "))); asking it to quit")
        for app in others { app.terminate() }

        let deadline = Date().addingTimeInterval(timeout)
        while pids.contains(where: isAlive), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        let stuck = pids.filter(isAlive)
        guard !stuck.isEmpty else {
            Log.write("launch: the other copy quit")
            return
        }
        Log.write("launch: the other copy didn't quit in \(Int(timeout)) s; force-quitting it")
        for pid in stuck {
            kill(pid, SIGKILL)
        }
        let killDeadline = Date().addingTimeInterval(1)
        while stuck.contains(where: isAlive), Date() < killDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// True while the process exists.
    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

}
