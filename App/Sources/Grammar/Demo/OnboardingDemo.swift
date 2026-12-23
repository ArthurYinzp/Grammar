#if DEBUG
import AppKit
import GrammarCore

/// DEBUG `--onboarding-demo [step] [--dark] [--trusted] [--key]`: the real onboarding window with sample state (its
/// own `UserDefaults` suite), shown without activating. For screenshots. `--apple-model <state>` sets Apple's card
/// (default: what this Mac says); `--key` shows a saved DeepSeek key.
@MainActor
enum OnboardingDemo {
    private static var controller: OnboardingWindowController?

    static func show(step: OnboardingStep, dark: Bool, trusted: Bool) {
        let suite = "com.arthuryin.grammar.onboarding-demo"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults)
        let args = CommandLine.arguments
        settings.popupStyle = args.contains("--island") ? .island : args.contains("--bubble") ? .bubble : .card

        let model = OnboardingModel(updates: UpdateController())
        model.step = step
        model.trusted = trusted
        model.askedForAccess = !trusted
        model.hasKey = args.contains("--key")
        model.appleModel = AppleIntelligence.current()
        model.engine = model.appleModel.isAvailable ? .ready(model: AppleModel.displayName, cloud: false)
            : model.hasKey ? .ready(model: "DeepSeek", cloud: true)
            : .unavailable(AppleModel.unavailableMessage(model.appleModel))
        if step == .tryIt {
            let text = OnboardingModel.sample
            let fixes: [(String, String)] = [("Their", "They're"), ("libary", "library"), ("tomorow", "tomorrow"),
                                             ("dont", "doesn't"), ("were", "where")]
            let ns = text as NSString
            let edits = fixes.map { o, r in Edit(range: ns.range(of: o), original: o, replacement: r) }
            model.tryState = .done(text: text, edits: edits, seconds: 1.3)
        }
        let c = OnboardingWindowController(model: model, settings: settings)
        controller = c
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        c.show(activate: false)
        DemoSnapshot.scheduleIfRequested(c.debugWindow)
        print("onboarding window \(c.windowNumber)")
        fflush(stdout)
    }
}
#endif
