#if DEBUG
import AppKit
import GrammarCore

/// With `GRAMMAR_DEMO_SNAPSHOT=<file.png>` the demos draw their window into that file after a moment and quit. It
/// works while the screen is locked, where `screencapture` can't see windows (the glass blur isn't drawn).
@MainActor
enum DemoSnapshot {
    static func scheduleIfRequested(_ window: NSWindow?, after delay: TimeInterval = 1.2) {
        guard let path = ProcessInfo.processInfo.environment["GRAMMAR_DEMO_SNAPSHOT"], let window else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let view = window.contentView?.superview ?? window.contentView else { exit(2) }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("snapshot: bounds \(view.bounds) \(window.frame)"); exit(3) }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { exit(4) }
            try? png.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
    }
}

/// DEBUG `--popover-demo [--dark] [--use-apple [--apple-model <state>]]`: the menu-bar popover under a fake status item.
@MainActor
enum PopoverDemo {
    private static var panel: PopoverPanel?

    static func show(dark: Bool) {
        let suite = "com.arthuryin.grammar.popover-demo"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults)
        settings.underlineAsYouType = true
        settings.checkLevel = .grammar
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let p = PopoverPanel(settings: settings)
        let a = AppleIntelligence.current() == .osTooOld && AppleIntelligence.forced == nil ? .available
            : AppleIntelligence.current()
        p.model.status = a.isAvailable ? PopoverStatus(kind: .ready, text: "Ready · \(AppleModel.displayName)")
            : PopoverStatus(kind: .error, text: AppleIntelligence.shortStatus(a))
        p.model.balance = "¥110.00"
        p.model.appName = "Notes"
        p.model.appBundleID = "com.apple.Notes"
        panel = p
        let screen = NSScreen.main
        let f = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        p.show(under: CGRect(x: f.midX, y: f.maxY - 24, width: 28, height: 24), screen: screen)
        DemoSnapshot.scheduleIfRequested(p.debugWindow)
        print("popover window \(p.windowNumber)")
        fflush(stdout)
    }
}
#endif
