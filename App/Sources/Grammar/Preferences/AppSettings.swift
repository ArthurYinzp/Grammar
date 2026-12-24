import Combine
import Foundation
import GrammarChecks
import GrammarCore

/// Correction popup style (design_code.md §5.4–5.6, Settings › General › Correction popup).
enum PopupStyle: String, CaseIterable {
    case card, bubble, island

    var title: String {
        switch self {
        case .card: String(localized: "Glass card")
        case .bubble: String(localized: "Anchored bubble")
        case .island: String(localized: "Island")
        }
    }
}

// `EnglishVariant` (§9 `englishVariant`) and `CheckLevel` (§9 `checkLevel`) live in GrammarCore
// (`CheckOptions`): the variant picks the session's prompt, the level filters the edits.

extension CheckLevel {
    var title: String {
        switch self {
        case .spelling: String(localized: "Spelling")
        case .grammar: String(localized: "Grammar")
        case .full: String(localized: "Full")
        }
    }
}

/// User settings stored in `UserDefaults` (design_code.md §9), shared by the check flow, the menu-bar popover
/// and the Settings window. The DeepSeek key lives in the Keychain (`APIKeyStore`), never here.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults
    /// The pre-dual-mode setting stored `modelSource`; "cloud" was the user's explicit choice of DeepSeek.
    /// Keep honouring it when online checks are on instead of silently switching the base checker to Apple.
    let prefersCloudBase: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        SettingsMigration.run(on: defaults)
        prefersCloudBase = defaults.string(forKey: Key.legacyModelSource) == "cloud"
        popupStyle = PopupStyle(rawValue: defaults.string(forKey: Key.popupStyle) ?? "") ?? .card
        explainFixes = defaults.object(forKey: Key.explainFixes) as? Bool ?? true
        englishVariant = EnglishVariant(rawValue: defaults.string(forKey: Key.englishVariant) ?? "") ?? .us
        checkLevel = CheckLevel(rawValue: defaults.string(forKey: Key.checkLevel) ?? "") ?? .full
        improve = defaults.object(forKey: Key.improve) as? Bool ?? false
        casualMode = defaults.object(forKey: Key.casualMode) as? Bool ?? true
        protectTokens = defaults.object(forKey: Key.protectTokens) as? Bool ?? true
        oxfordComma = defaults.object(forKey: Key.oxfordComma) as? Bool ?? false
        underlineAsYouType = defaults.object(forKey: Key.underlineAsYouType) as? Bool ?? true
        appModes = StoredSettings.appModes(defaults)
        checkedApps = defaults.dictionary(forKey: Key.checkedApps) as? [String: String] ?? [:]
        codeLearning = defaults.data(forKey: Key.codeLearning)
            .flatMap { try? JSONDecoder().decode(CodeAppLearner.self, from: $0) } ?? CodeAppLearner()
        suppressions = defaults.data(forKey: Key.suppressions)
            .flatMap { try? JSONDecoder().decode(SuppressionStore.self, from: $0) } ?? SuppressionStore()
        hotkey = defaults.data(forKey: Key.hotkey).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            ?? .default
        let keys = defaults.data(forKey: Key.popupKeys).flatMap { try? JSONDecoder().decode(PopupKeyMap.self, from: $0) }
            ?? .default
        popupKeys = keys
        logEnabled = defaults.bool(forKey: Key.logEnabled)
        logSnippets = defaults.bool(forKey: Key.logSnippets)
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        lastSettingsPane = defaults.string(forKey: Key.lastSettingsPane) ?? "general"
        colorTone = ColorTone(rawValue: defaults.string(forKey: Key.colorTone) ?? "") ?? .muted
        popupOpacity = (defaults.object(forKey: Key.popupOpacity) as? Double).map { min(1, max(0, $0)) }
            ?? DS.popupOpacityDefault
        underlineCurve = (defaults.object(forKey: Key.underlineCurve) as? Double).map { min(1, max(0, $0)) }
            ?? DS.underlineCurveDefault
        cloudModelIDs = defaults.dictionary(forKey: Key.cloudModelIDs) as? [String: String] ?? [:]
        onlineChecksEnabled = defaults.object(forKey: Key.onlineChecksEnabled) as? Bool ?? true
        onboardingDone = defaults.bool(forKey: Key.onboardingDone)
        enabledChecks = StoredSettings.checks(defaults)
        skillToggles = defaults.data(forKey: Key.skillToggles)
            .flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        targetTone = Tone(rawValue: defaults.string(forKey: Key.targetTone) ?? "")
        citationStyle = CitationStyle(rawValue: defaults.string(forKey: Key.citationStyle) ?? "")
        styleGuideText = defaults.string(forKey: Key.styleGuideText) ?? ""
        dictionaryText = defaults.string(forKey: Key.dictionaryText) ?? ""
        snippetsText = defaults.string(forKey: Key.snippetsText) ?? ""
        paragraphBar = defaults.object(forKey: Key.paragraphBar) as? Bool ?? true
        audience = defaults.string(forKey: Key.audience) ?? ""
        englishLevel = EnglishLevel(rawValue: defaults.string(forKey: Key.englishLevel) ?? "")
        rubricText = defaults.string(forKey: Key.rubricText) ?? ""
    }

    typealias Key = StoredSettings.Key


    /// Last version shown by the What's New window (persisted in this settings store's `defaults`).
    var whatsNewLastVersion: String? {
        get { defaults.string(forKey: Key.whatsNewLastVersion) }
        set { defaults.set(newValue, forKey: Key.whatsNewLastVersion) }
    }

    /// Single coalesced publisher firing whenever any writing or check setting changes (replaces 13+
    /// manual per-property Combine subscriptions in `AppDelegate`).
    var writingConfigDidChange: AnyPublisher<Void, Never> {
        let streams: [AnyPublisher<Void, Never>] = [
            $improve.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $checkLevel.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $casualMode.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $protectTokens.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $oxfordComma.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $onlineChecksEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $enabledChecks.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $targetTone.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $citationStyle.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $dictionaryText.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $styleGuideText.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $englishLevel.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $skillToggles.dropFirst().map { _ in () }.eraseToAnyPublisher(),
        ]
        return Publishers.MergeMany(streams)
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    // MARK: Checks (GrammarChecks)

    /// The checks turned on in Settings › Writing › Checks (`CheckRegistry`). Default `StandardChecks.defaultEnabled`.
    @Published var enabledChecks: Set<CheckID> {
        didSet { defaults.set(enabledChecks.map(\.rawValue).sorted(), forKey: Key.enabledChecks) }
    }

    func isCheckOn(_ id: CheckID) -> Bool { enabledChecks.contains(id) }

    func setCheck(_ id: CheckID, on: Bool) {
        if on { enabledChecks.insert(id) } else { enabledChecks.remove(id) }
    }

    /// Settings › Skills: skill ID → user's explicit on/off choice. Missing means the skill file's `enabled`
    /// default, so a newly added valid file can switch on or off without writing a migration.
    @Published var skillToggles: [String: Bool] {
        didSet {
            defaults.set(try? JSONEncoder().encode(skillToggles), forKey: Key.skillToggles)
        }
    }

    func isSkillOn(_ id: String, default enabled: Bool) -> Bool {
        skillToggles[id] ?? enabled
    }

    func setSkill(_ id: String, on: Bool) {
        skillToggles[id] = on
    }

    /// Brand tone: the tone the writing should have (tone fixes, paraphrase). Nil: tone is only detected.
    @Published var targetTone: Tone? {
        didSet { defaults.set(targetTone?.rawValue, forKey: Key.targetTone) }
    }

    /// Referencing style; nil: the style most of the text uses.
    @Published var citationStyle: CitationStyle? {
        didSet { defaults.set(citationStyle?.rawValue, forKey: Key.citationStyle) }
    }

    /// Style guide lines (`StyleGuide.parse`).
    @Published var styleGuideText: String {
        didSet { defaults.set(styleGuideText, forKey: Key.styleGuideText) }
    }

    /// Personal dictionary, one word per line (`PersonalDictionary.parse`).
    @Published var dictionaryText: String {
        didSet { defaults.set(dictionaryText, forKey: Key.dictionaryText) }
    }

    /// Snippets, "trigger = expansion" per line (`Snippets.parse`).
    @Published var snippetsText: String {
        didSet { defaults.set(snippetsText, forKey: Key.snippetsText) }
    }

    /// The bar beside the paragraph with the caret (`ParagraphGutterController`). Default on; the shortcut works either way.
    @Published var paragraphBar: Bool {
        didSet { defaults.set(paragraphBar, forKey: Key.paragraphBar) }
    }

    /// Who reads the text (document panel: reader reactions, paraphrase).
    @Published var audience: String {
        didSet { defaults.set(audience, forKey: Key.audience) }
    }

    /// The writer's own English level: rewrites and wording suggestions stay within it. Nil (default): not set.
    @Published var englishLevel: EnglishLevel? {
        didSet { defaults.set(englishLevel?.rawValue, forKey: Key.englishLevel) }
    }

    /// The marking rubric (document panel › Reader & Grade).
    @Published var rubricText: String {
        didSet { defaults.set(rubricText, forKey: Key.rubricText) }
    }

    /// Default `.card`.
    @Published var popupStyle: PopupStyle {
        didSet { defaults.set(popupStyle.rawValue, forKey: Key.popupStyle) }
    }

    /// Show the reason line on the card, bubble and island. Default on.
    @Published var explainFixes: Bool {
        didSet { defaults.set(explainFixes, forKey: Key.explainFixes) }
    }

    /// Default US. Picks the system prompt (`Prompt.system(for:)`), fixed until the user switches.
    @Published var englishVariant: EnglishVariant {
        didSet { defaults.set(englishVariant.rawValue, forKey: Key.englishVariant) }
    }

    /// Default full. Filters the edits by category (`EditFilter.allows`).
    @Published var checkLevel: CheckLevel {
        didSet { defaults.set(checkLevel.rawValue, forKey: Key.checkLevel) }
    }

    /// Context-aware optimization (clarity, fluency, style, tone and writing reports). Off keeps only
    /// correctness checks: spelling, grammar, punctuation and Chinese translation. Default off.
    @Published var improve: Bool {
        didSet { defaults.set(improve, forKey: Key.improve) }
    }

    /// Casual mode in chat apps (`AppRules.chatApps`). Default on.
    @Published var casualMode: Bool {
        didSet { defaults.set(casualMode, forKey: Key.casualMode) }
    }

    /// Protect names, code and links (`ProtectedTokens`). Default on.
    @Published var protectTokens: Bool {
        didSet { defaults.set(protectTokens, forKey: Key.protectTokens) }
    }

    /// Oxford comma (`CheckOptions.oxfordComma`): off drops fixes that add a serial comma, on drops fixes
    /// that remove one. Default off.
    @Published var oxfordComma: Bool {
        didSet { defaults.set(oxfordComma, forKey: Key.oxfordComma) }
    }

    /// Default on. Controls whether focus tracking and checks-as-you-type run.
    @Published var underlineAsYouType: Bool {
        didSet { defaults.set(underlineAsYouType, forKey: Key.underlineAsYouType) }
    }

    /// Settings › Apps: bundle ID → mode. Missing means `on`. The popover's "Pause in {App}" sets `off` too.
    @Published var appModes: [String: AppMode] {
        didSet { defaults.set(appModes.mapValues(\.rawValue), forKey: Key.appModes) }
    }

    /// Learned Manual (`CodeAppLearner`): apps whose fields kept holding code. Bundle IDs and counts only.
    @Published var codeLearning: CodeAppLearner {
        didSet { defaults.set(try? JSONEncoder().encode(codeLearning), forKey: Key.codeLearning) }
    }

    /// Persistent privacy-preserving suppression rules (hashed ignored instances, muted rules, muted categories per app).
    @Published var suppressions: SuppressionStore {
        didSet { defaults.set(try? JSONEncoder().encode(suppressions), forKey: Key.suppressions) }
    }

    /// A rule turned off under an ID it no longer has stays off.
    func keepRulesMuted(renamed: [String: String]) {
        guard suppressions.mutedRules.contains(where: { renamed[$0] != nil }) else { return }
        suppressions.renameMutedRules(renamed)
    }

    /// Apps the user has checked in at least once (bundle ID → name), listed in Settings › Apps.
    @Published var checkedApps: [String: String] {
        didSet { defaults.set(checkedApps, forKey: Key.checkedApps) }
    }

    /// The global check shortcut. Default ⌃⌥G.
    @Published var hotkey: Shortcut {
        didSet { defaults.set(try? JSONEncoder().encode(hotkey), forKey: Key.hotkey) }
    }

    /// The keys of the correction popups (Settings › Shortcuts › In the popup). Default ⏎ ⇧⏎ ⇥ ← → Esc.
    @Published var popupKeys: PopupKeyMap {
        didSet {
            defaults.set(try? JSONEncoder().encode(popupKeys), forKey: Key.popupKeys)
        }
    }

    /// Write the diagnostics logs at all (Settings › General). Default off: nothing goes to
    /// ~/Library/Logs/Grammar/ until the user turns it on.
    @Published var logEnabled: Bool {
        didSet { defaults.set(logEnabled, forKey: Key.logEnabled) }
    }

    /// Short text snippets in the log (Settings › General). Off logs lengths only. Default off.
    @Published var logSnippets: Bool {
        didSet { defaults.set(logSnippets, forKey: Key.logSnippets) }
    }

    /// The status item is visible. Default on.
    @Published var showInMenuBar: Bool {
        didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar) }
    }

    /// The Settings pane shown last (`SettingsPane` raw value).
    @Published var lastSettingsPane: String {
        didSet { defaults.set(lastSettingsPane, forKey: Key.lastSettingsPane) }
    }

    /// The Settings window's size the user left it at (only the size: the window opens centered). Nil until
    /// the window has been resized once, or when the stored value can't be read.
    var settingsWindowSize: CGSize? {
        get {
            guard let a = defaults.array(forKey: Key.settingsWindowSize) as? [Double], a.count == 2,
                  a[0].isFinite, a[1].isFinite, a[0] > 0, a[1] > 0 else { return nil }
            return CGSize(width: a[0], height: a[1])
        }
        set {
            if let s = newValue {
                defaults.set([Double(s.width), Double(s.height)], forKey: Key.settingsWindowSize)
            } else {
                defaults.removeObject(forKey: Key.settingsWindowSize)
            }
        }
    }

    /// Settings › Appearance: how vivid the brand and category colors are (`ColorTone`). Default `.muted`.
    @Published var colorTone: ColorTone {
        didSet {
            defaults.set(colorTone.rawValue, forKey: Key.colorTone)
        }
    }

    /// Settings › Appearance: how opaque the correction popups are, 0 (most transparent) … 1 (solid). Default
    /// `DS.popupOpacityDefault`, the standard glass.
    @Published var popupOpacity: Double {
        didSet {
            defaults.set(popupOpacity, forKey: Key.popupOpacity)
        }
    }

    /// Settings › Appearance: how curvy the wavy underline is, 0 (flattest, still wavy, the default) … 1
    /// (the full wave).
    @Published var underlineCurve: Double {
        didSet {
            defaults.set(underlineCurve, forKey: Key.underlineCurve)
        }
    }

    /// The one cloud provider: DeepSeek.
    var cloudProvider: CloudProvider { .deepSeek }

    /// Provider raw value → model ID (a catalog ID or one the user typed). Missing means the provider's default.
    @Published var cloudModelIDs: [String: String] {
        didSet { defaults.set(cloudModelIDs, forKey: Key.cloudModelIDs) }
    }

    /// “Use DeepSeek for checks”. Off: automatic and hotkey checks use Apple's model only; explicit document
    /// panel and paragraph-action buttons still require a key and remain user-initiated network requests.
    @Published var onlineChecksEnabled: Bool {
        didSet { defaults.set(onlineChecksEnabled, forKey: Key.onlineChecksEnabled) }
    }

    /// The onboarding window was finished or closed once. Until then a launch shows it.
    @Published var onboardingDone: Bool {
        didSet { defaults.set(onboardingDone, forKey: Key.onboardingDone) }
    }

    func cloudModel(for provider: CloudProvider) -> CloudModel {
        CloudCatalog.model(id: cloudModelIDs[provider.rawValue], provider: provider)
    }

    /// The DeepSeek model: it reviews next to Apple's model, or checks alone where Apple's model can't answer.
    var cloudModel: CloudModel { cloudModel(for: .deepSeek) }

    /// The cloud half of dual mode: requires `onlineChecksEnabled`.
    var dualMode: Bool { onlineChecksEnabled }

    /// The DeepSeek model dual mode uses.
    var dualModel: CloudModel { cloudModel }
}
