import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // menu-bar only, no Dock icon
    #if DEBUG
    // `.build/debug/Grammar --gallery`: only the design component gallery, no hotkey or checks.
    if CommandLine.arguments.contains("--gallery") {
        DesignGallery.show(activate: false)
        print("gallery window \(DesignGallery.windowNumber)")
        fflush(stdout)
        app.run()
        return
    }
    // `.build/debug/Grammar --demo-popups`: the real card and toast windows with sample content, placed
    // around a fake field in the middle of the main screen. Never takes the keyboard. Prints window numbers.
    // `.build/debug/Grammar --settings-demo [pane] [--dark] [--recording] [--bubble]
    // `: only the Settings
    // window with sample state (its own defaults suite), shown without activating. Prints its window number.
    if let i = CommandLine.arguments.firstIndex(of: "--settings-demo") {
        let args = CommandLine.arguments
        let pane = args.indices.contains(i + 1) ? SettingsPane(rawValue: args[i + 1]) : nil
        SettingsDemo.show(pane: pane ?? .general, dark: args.contains("--dark"),
                          recording: args.contains("--recording"), bubble: args.contains("--bubble"))
        app.run()
        return
    }
    // `.build/debug/Grammar --onboarding-demo [welcome|access|model|tryIt|popup|done] [--dark] [--trusted]
    // [--key]`: only the onboarding window with sample state, shown without activating.
    if let i = CommandLine.arguments.firstIndex(of: "--onboarding-demo") {
        let args = CommandLine.arguments
        let name = args.indices.contains(i + 1) ? args[i + 1] : ""
        let step = OnboardingStep.allCases.first { "\($0)" == name } ?? .welcome
        OnboardingDemo.show(step: step, dark: args.contains("--dark"), trusted: args.contains("--trusted"))
        app.run()
        return
    }
    // `.build/debug/Grammar --whats-new-demo [--from <version>|--from-none] [--current <version>] [--dark]`:
    // the What's new window with the shipped content.
    if CommandLine.arguments.contains("--whats-new-demo") {
        WhatsNewDemo.show(CommandLine.arguments)
        app.run()
        return
    }
    // `.build/debug/Grammar --popover-demo [--dark]`: the menu-bar popover under a fake icon.
    if CommandLine.arguments.contains("--popover-demo") {
        PopoverDemo.show(dark: CommandLine.arguments.contains("--dark"))
        app.run()
        return
    }
    // `.build/debug/Grammar --paragraph-demo [menu|nokey|rewrite|ai] [--dark]`: the paragraph list or a result.
    if let i = CommandLine.arguments.firstIndex(of: "--paragraph-demo") {
        let args = CommandLine.arguments
        ParagraphDemo.show(args.indices.contains(i + 1) ? args[i + 1] : "menu", dark: args.contains("--dark"))
        app.run()
        return
    }
    // `.build/debug/Grammar --contrast-probe`: glass over flat backdrops, for contrast measurements (§11).
    if CommandLine.arguments.contains("--contrast-probe") {
        ContrastProbe.show()
        app.run()
        return
    }
    // `.build/debug/Grammar --probe-field <bundle id> [word …] [--select word]`: what the text adapter sees
    // in that app's focused field (FieldProbe.swift). Prints and exits.
    if CommandLine.arguments.contains("--probe-field") {
        FieldProbe.run(CommandLine.arguments)
        return
    }
    if CommandLine.arguments.contains("--demo-popups") {
        DemoPopups.show()
        app.run()
        return
    }
    #endif
    SingleInstance.takeOver()  // a copy still running (app replaced on disk while open) quits first
    LegacyMigration.run()  // before AppDelegate reads settings, keys or logs
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
