#if DEBUG
import AppKit
import GrammarCore

/// DEBUG `--popover-demo [--dark] [--no-access] [--use-apple [--apple-model <state>]]`: the menu-bar popover under a fake status item.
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
        let p = PopoverPanel(settings: settings, updates: UpdateController())
        let a = AppleIntelligence.current() == .osTooOld && AppleIntelligence.forced == nil ? .available
            : AppleIntelligence.current()
        p.model.status = a.isAvailable ? PopoverStatus(kind: .ready, text: "Ready · \(AppleModel.displayName)")
            : PopoverStatus(kind: .error, text: AppleIntelligence.shortStatus(a))
        p.model.balance = "¥110.00"
        p.model.modelID = AppleIntelligence.id
        p.model.modelName = "\(AppleModel.displayName) + DeepSeek"
        if CommandLine.arguments.contains("--no-access") {
            p.model.needsAccess = true
            p.model.status = PopoverStatus(kind: .error, text: "Not ready")
        }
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
