#if DEBUG
import AppKit
import GrammarCore

/// DEBUG `--whats-new-demo [--from <version>|--from-none] [--current <version>] [--changelog] [--dark]`: the window with the
/// shipped content, as after an update from `--from` (default: the second entry) to `--current` (default: the
/// newest entry). `GRAMMAR_DEMO_SNAPSHOT=<png>` draws it into a file.
@MainActor
enum WhatsNewDemo {
    private static var controller: WhatsNewWindowController?

    static func show(_ args: [String]) {
        NSApp.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        let all = WhatsNewContent.load()
        let current = value("--current") ?? all.first?.version ?? "1.0.0"
        let from = args.contains("--from-none") ? nil : (value("--from") ?? (all.count > 1 ? all[1].version : nil))
        let changelog = args.contains("--changelog")
        let releases = changelog ? WhatsNew.history(all, upTo: current) : WhatsNew.releases(all, from: from, to: current)
        guard !releases.isEmpty else {
            print("whats-new demo: no entries between \(from ?? "nil") and \(current)")
            exit(1)
        }
        let c = WhatsNewWindowController(from: from, releases: releases, folder: WhatsNewContent.folder,
                                         changelog: changelog)
        controller = c
        c.show()
        DemoSnapshot.scheduleIfRequested(c.debugWindow)
        print("whats-new window \(c.windowNumber)")
        fflush(stdout)
    }
}
#endif
