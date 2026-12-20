import AppKit
import GrammarCore

/// When the What's new window opens (design_code.md §8.12): once after an update, or from the right-click menu.
@MainActor
final class WhatsNewController {
    private static let seenKey = "whatsNewLastVersion"

    private let settings: AppSettings
    private let messages: MessagePresenter
    private var window: WhatsNewWindowController?

    init(settings: AppSettings, messages: MessagePresenter) {
        self.settings = settings
        self.messages = messages
    }

    var isVisible: Bool { window?.isVisible == true }

    /// Once per version, at launch: the window with what changed since the version this Mac ran before. A fresh
    /// install only records the version (the Welcome window explains the app). Decided by `WhatsNew.decide` (Core).
    func showIfDue() {
        let current = WhatsNewContent.currentVersion
        let defaults = UserDefaults.standard
        switch WhatsNew.decide(current: current, lastSeen: defaults.string(forKey: Self.seenKey),
                               onboardingDone: settings.onboardingDone, all: WhatsNewContent.load()) {
        case .none:
            return
        case .record:
            defaults.set(current, forKey: Self.seenKey)
        case .show(let from, let releases):
            defaults.set(current, forKey: Self.seenKey)
            Log.write("whats-new: shown for \(current) (from \(from ?? "an older build"), \(releases.count) entries)")
            show(from: from, releases: releases, activate: false)
        }
    }

    /// This version's entry (the user asked, so the window may take the keyboard). A build whose version has no
    /// entry, or a hidden one, shows the newest entry that has text.
    func showCurrent() {
        let all = WhatsNewContent.load()
        var releases = WhatsNew.releases(all, from: nil, to: WhatsNewContent.currentVersion)
        if releases.isEmpty { releases = all.first { !$0.isEmpty }.map { [$0] } ?? [] }
        guard !releases.isEmpty else {
            messages.toast(.info, String(localized: "Nothing to show"), detail: String(localized: "This build has no release notes"),
                           symbol: "info", near: nil, duration: 4)
            return
        }
        show(from: nil, releases: releases, activate: true)
    }

    /// Every release with text up to this version (Settings › About › Changelog).
    func showChangelog() {
        let all = WhatsNewContent.load()
        let current = WhatsNewContent.currentVersion
        var releases = WhatsNew.history(all, upTo: current)
        if releases.isEmpty { releases = all.filter { !$0.isEmpty } }
        guard !releases.isEmpty else {
            messages.toast(.info, String(localized: "Nothing to show"), detail: String(localized: "This build has no release notes"),
                           symbol: "info", near: nil, duration: 4)
            return
        }
        show(from: nil, releases: releases, activate: true, changelog: true)
    }

    private func show(from: String?, releases: [WhatsNewRelease], activate: Bool, changelog: Bool = false) {
        // One window at a time; a different list replaces the open one.
        if let w = window, w.isVisible {
            if w.matches(releases: releases, changelog: changelog) { w.show(activate: activate); return }
            w.onClose = nil
            w.close()
        }
        let w = WhatsNewWindowController(from: from, releases: releases, folder: WhatsNewContent.folder, changelog: changelog)
        // Not inside `windowWillClose`: that would drop the last reference to the window while it closes.
        w.onClose = { [weak self, weak w] in
            DispatchQueue.main.async { if let self, self.window === w { self.window = nil } }
        }
        window = w
        w.show(activate: activate)
    }
}
