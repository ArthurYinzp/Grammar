#if DEBUG
import AppKit

/// The DEBUG command-line modes: each shows one part of the interface with sample state (its own `UserDefaults` suite
/// where it needs settings), without the hotkey, checks or the keyboard, and prints its window number.
///
/// - `--gallery`: the design components.
/// - `--demo-popups [--all]`: the real card and toast windows around a fake field in the middle of the main screen.
/// - `--settings-demo [pane] [--dark] [--recording] [--bubble]`: the Settings window.
/// - `--onboarding-demo [welcome|access|model|tryIt|popup|done] [--dark] [--trusted] [--key]`: the Welcome window.
/// - `--whats-new-demo [--from <version>|--from-none] [--current <version>] [--dark]`: the shipped What's new content.
/// - `--popover-demo [--dark]`: the menu-bar popover under a fake icon.
/// - `--paragraph-demo [menu|nokey|rewrite|ai] [--dark]`: the paragraph list or a result.
/// - `--document-demo [tab] [--dark] [--nokey|--busy|--error|--empty]`: the document panel.
/// - `--contrast-probe`: glass over flat backdrops, for contrast measurements.
/// - `--probe-field <bundle id> [word …] [--select word]`: what the text adapter sees in that app's focused field.
///   Prints and exits.
@MainActor
enum DemoLauncher {
    /// Runs the mode `args` ask for, until its window closes the app. False when they ask for none: a normal launch.
    static func run(_ args: [String], in app: NSApplication) -> Bool {
        let dark = args.contains("--dark")
        /// The word after `flag`; nil without the flag, empty when nothing follows it.
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).map { args.indices.contains($0 + 1) ? args[$0 + 1] : "" }
        }
        if args.contains("--probe-field") {
            Task {
                await FieldProbe.run(args)
                exit(0)
            }
            RunLoop.main.run()
        }
        if args.contains("--gallery") {
            DesignGallery.show(activate: false)
            print("gallery window \(DesignGallery.windowNumber)")
            fflush(stdout)
        } else if let pane = value(after: "--settings-demo") {
            SettingsDemo.show(pane: SettingsPane(rawValue: pane) ?? .general, dark: dark,
                              recording: args.contains("--recording"), bubble: args.contains("--bubble"))
        } else if let name = value(after: "--onboarding-demo") {
            OnboardingDemo.show(step: OnboardingStep.allCases.first { "\($0)" == name } ?? .welcome, dark: dark,
                                trusted: args.contains("--trusted"))
        } else if args.contains("--whats-new-demo") {
            WhatsNewDemo.show(args)
        } else if args.contains("--popover-demo") {
            PopoverDemo.show(dark: dark)
        } else if let what = value(after: "--paragraph-demo") {
            ParagraphDemo.show(what.isEmpty ? "menu" : what, dark: dark)
        } else if let tab = value(after: "--document-demo") {
            DocumentDemo.show(tab: DocumentModel.Tab(rawValue: tab) ?? .overview, dark: dark, args: args)
        } else if args.contains("--contrast-probe") {
            ContrastProbe.show()
        } else if args.contains("--demo-popups") {
            DemoPopups.show()
        } else {
            return false
        }
        app.run()
        return true
    }
}
#endif
