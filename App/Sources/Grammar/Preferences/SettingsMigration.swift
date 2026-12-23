import Foundation
import GrammarChecks
import GrammarCore

/// Brings what older versions stored into the shape the app reads. Runs before the first read; each step changes
/// something once.
enum SettingsMigration {
    private typealias Key = StoredSettings.Key

    static func run(on defaults: UserDefaults) {
        movePausedApps(defaults)
        addReportChecks(defaults)
    }

    /// Before 2026-11-16 "Pause in {App}" kept its own list, which Settings › Apps didn't show. A paused app is now Off
    /// there; move the old list over once.
    private static func movePausedApps(_ defaults: UserDefaults) {
        guard let paused = defaults.stringArray(forKey: Key.legacyPausedApps) else { return }
        var modes = StoredSettings.appModes(defaults)
        for id in paused { modes[id] = .off }
        defaults.set(modes.mapValues(\.rawValue), forKey: Key.appModes)
        defaults.removeObject(forKey: Key.legacyPausedApps)
    }

    /// The email and writing-report checks came later: on once for settings stored before them.
    private static func addReportChecks(_ defaults: UserDefaults) {
        guard defaults.integer(forKey: Key.checkDefaultsVersion) < 1 else { return }
        let enabled = StoredSettings.checks(defaults).union([.email, .writingReports])
        defaults.set(enabled.map(\.rawValue).sorted(), forKey: Key.enabledChecks)
        defaults.set(1, forKey: Key.checkDefaultsVersion)
    }
}
