import AppKit

/// What happens around Grammar: which app is in front, Spaces and displays. Reports, decides nothing.
@MainActor
final class WorkspaceMonitor {
    /// Another app (never Grammar) came to the front.
    var onActivate: ((NSRunningApplication) -> Void)?
    var onSpaceChange: (() -> Void)?
    var onScreensChange: (() -> Void)?

    /// The app checks run in: the frontmost app, or the last one before Grammar came forward.
    private(set) var targetApp: NSRunningApplication?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var defaultObservers: [NSObjectProtocol] = []

    deinit {
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { workspace.removeObserver($0) }
        defaultObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func start() {
        guard workspaceObservers.isEmpty && defaultObservers.isEmpty else { return }
        targetApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, let app, app.processIdentifier != getpid() else { return }
                self.targetApp = app
                self.onActivate?(app)
            }
        })
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSpaceChange?() }
        })
        defaultObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onScreensChange?() }
        })
    }

    /// Gives the keyboard back to the app the user was in.
    func activateTarget() {
        guard let app = targetApp, !app.isTerminated else { return }
        app.activate()
    }
}
