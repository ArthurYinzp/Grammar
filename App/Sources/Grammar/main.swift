import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // menu-bar only, no Dock icon
    #if DEBUG
    if DemoLauncher.run(CommandLine.arguments, in: app) { return }
    #endif
    SingleInstance.takeOver()  // a copy still running (app replaced on disk while open) quits first
    LegacyMigration.run()  // before AppDelegate reads settings, keys or logs
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
