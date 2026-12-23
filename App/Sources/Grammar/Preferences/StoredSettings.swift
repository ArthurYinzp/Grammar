import Foundation
import GrammarChecks
import GrammarCore

/// How the settings are stored: the `UserDefaults` keys, and the values that both `AppSettings` and
/// `SettingsMigration` read. A key never changes: it holds what users chose.
enum StoredSettings {
    static func appModes(_ defaults: UserDefaults) -> [String: AppMode] {
        (defaults.dictionary(forKey: Key.appModes) as? [String: String] ?? [:]).compactMapValues { AppMode(rawValue: $0) }
    }

    static func checks(_ defaults: UserDefaults) -> Set<CheckID> {
        defaults.stringArray(forKey: Key.enabledChecks).map { Set($0.map(CheckID.init(rawValue:))) }
            ?? StandardChecks.defaultEnabled
    }

    enum Key {
        static let popupStyle = "popupStyle"
        static let explainFixes = "explainFixes"
        static let englishVariant = "englishVariant"
        static let checkLevel = "checkLevel"
        static let improve = "improve"
        static let casualMode = "casualMode"
        static let protectTokens = "protectTokens"
        static let oxfordComma = "oxfordComma"
        static let underlineAsYouType = "underlineAsYouType"
        static let legacyPausedApps = "pausedApps"
        static let appModes = "appModes"
        static let checkedApps = "checkedApps"
        static let codeLearning = "codeLearning"
        static let suppressions = "suppressions"
        static let hotkey = "hotkey"
        static let popupKeys = "popupKeys"
        static let logEnabled = Log.Key.enabled
        static let logSnippets = Log.Key.snippets
        static let showInMenuBar = "showInMenuBar"
        static let lastSettingsPane = "lastSettingsPane"
        static let settingsWindowSize = "settingsWindowSize"
        static let colorTone = "colorTone"
        static let popupOpacity = "popupOpacity"
        static let underlineCurve = "underlineCurve"
        /// Pre-dual-mode model choice, read only so an explicit cloud choice survives the migration.
        static let legacyModelSource = "modelSource"
        static let cloudModelIDs = "cloudModelIDs"
        static let onlineChecksEnabled = "onlineChecksEnabled"
        static let onboardingDone = "onboardingDone"
        static let enabledChecks = "enabledChecks"
        static let checkDefaultsVersion = "checkDefaultsVersion"
        static let skillToggles = "skillToggles"
        static let targetTone = "targetTone"
        static let citationStyle = "citationStyle"
        static let styleGuideText = "styleGuideText"
        static let dictionaryText = "dictionaryText"
        static let snippetsText = "snippetsText"
        static let paragraphBar = "paragraphBar"
        static let audience = "audience"
        static let englishLevel = "englishLevel"
        static let rubricText = "rubricText"
        static let whatsNewLastVersion = "whatsNewLastVersion"
    }
}
