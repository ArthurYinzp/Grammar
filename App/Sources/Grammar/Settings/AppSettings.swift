import Foundation
import GrammarChecks
import GrammarCore

/// Correction popup style (design_code.md §5.4–5.6, Settings › General › Correction popup).
enum PopupStyle: String, CaseIterable {
    case card, bubble, island

    var title: String {
        switch self {
        case .card: String(localized: "Glass Card")
        case .bubble: String(localized: "Anchored Bubble")
        case .island: String(localized: "Island HUD")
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
        var modes = (defaults.dictionary(forKey: Key.appModes) as? [String: String] ?? [:])
            .compactMapValues { AppMode(rawValue: $0) }
        // Before 2026-11-16 "Pause in {App}" kept its own list, which Settings › Apps didn't show. A paused
        // app is now Off there; move the old list over once.
        if let paused = defaults.stringArray(forKey: Key.legacyPausedApps) {
            for id in paused { modes[id] = .off }
            defaults.set(modes.mapValues(\.rawValue), forKey: Key.appModes)
            defaults.removeObject(forKey: Key.legacyPausedApps)
        }
        appModes = modes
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
        PopupKeyMap.current = keys
        logEnabled = defaults.bool(forKey: Key.logEnabled)
        logSnippets = defaults.bool(forKey: Key.logSnippets)
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        lastSettingsPane = defaults.string(forKey: Key.lastSettingsPane) ?? "general"
        let tone = ColorTone(rawValue: defaults.string(forKey: Key.colorTone) ?? "") ?? .muted
        colorTone = tone
        DS.tone = tone
        let opacity = (defaults.object(forKey: Key.popupOpacity) as? Double).map { min(1, max(0, $0)) }
            ?? DS.popupOpacityDefault
        popupOpacity = opacity
        DS.popupOpacity = opacity
        PopupLook.shared.opacity = opacity
        let curve = (defaults.object(forKey: Key.underlineCurve) as? Double).map { min(1, max(0, $0)) }
            ?? DS.underlineCurveDefault
        underlineCurve = curve
        DS.underlineCurve = curve
        cloudModelIDs = defaults.dictionary(forKey: Key.cloudModelIDs) as? [String: String] ?? [:]
        onlineChecksEnabled = defaults.object(forKey: Key.onlineChecksEnabled) as? Bool ?? true
        ollamaEnabled = defaults.object(forKey: Key.ollamaEnabled) as? Bool ?? false
        ollamaBaseURL = defaults.string(forKey: Key.ollamaBaseURL) ?? OllamaClient.defaultBaseURLString
        ollamaModel = defaults.string(forKey: Key.ollamaModel) ?? OllamaClient.defaultModel
        ollamaKeepAlive = defaults.string(forKey: Key.ollamaKeepAlive) ?? OllamaClient.defaultKeepAlive
        onboardingDone = defaults.bool(forKey: Key.onboardingDone)
        var enabled = defaults.stringArray(forKey: Key.enabledChecks).map { Set($0.map(CheckID.init(rawValue:))) }
            ?? StandardChecks.defaultEnabled
        if defaults.integer(forKey: Key.checkDefaultsVersion) < 1 {
            enabled.formUnion([.email, .writingReports])
            defaults.set(enabled.map(\.rawValue).sorted(), forKey: Key.enabledChecks)
            defaults.set(1, forKey: Key.checkDefaultsVersion)
        }
        enabledChecks = enabled
        skillToggles = defaults.data(forKey: Key.skillToggles)
            .flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        targetTone = Tone(rawValue: defaults.string(forKey: Key.targetTone) ?? "")
        citationStyle = CitationStyle(rawValue: defaults.string(forKey: Key.citationStyle) ?? "")
        styleGuideText = defaults.string(forKey: Key.styleGuideText) ?? ""
        dictionaryText = defaults.string(forKey: Key.dictionaryText) ?? ""
        snippetsText = defaults.string(forKey: Key.snippetsText) ?? ""
        paragraphBar = defaults.object(forKey: Key.paragraphBar) as? Bool ?? true
        audience = defaults.string(forKey: Key.audience) ?? ""
        rubricText = defaults.string(forKey: Key.rubricText) ?? ""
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
        /// Read by `Log.write` (any thread) straight from `UserDefaults.standard`.
        static let logEnabled = "logEnabled"
        /// Read by `Log.snippet` / `Log.pair` (any thread) straight from `UserDefaults.standard`.
        static let logSnippets = "logSnippets"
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
        static let ollamaEnabled = "ollamaEnabled"
        static let ollamaBaseURL = "ollamaBaseURL"
        static let ollamaModel = "ollamaModel"
        static let ollamaKeepAlive = "ollamaKeepAlive"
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
        static let rubricText = "rubricText"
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

    /// The marking rubric (document panel › Reader & Grade).
    @Published var rubricText: String {
        didSet { defaults.set(rubricText, forKey: Key.rubricText) }
    }

    /// What the checks read from the settings.
    var checkContext: CheckContext {
        CheckContext(variant: englishVariant, targetTone: targetTone, citationStyle: citationStyle,
                     styleGuide: StyleGuide.parse(styleGuideText),
                     audience: audience, rubric: rubricText,
                     personalDictionary: PersonalDictionary.parse(dictionaryText))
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
            PopupKeyMap.current = popupKeys
        }
    }

    /// Write the diagnostics logs at all (Settings › Privacy). Default off: nothing goes to
    /// ~/Library/Logs/Grammar/ until the user turns it on.
    @Published var logEnabled: Bool {
        didSet { defaults.set(logEnabled, forKey: Key.logEnabled) }
    }

    /// Short text snippets in the log (Settings › Privacy). Off logs lengths only. Default off.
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
    /// Sets `DS.tone`, which every brand and category color reads when it's drawn.
    @Published var colorTone: ColorTone {
        didSet {
            DS.tone = colorTone
            defaults.set(colorTone.rawValue, forKey: Key.colorTone)
        }
    }

    /// Settings › Appearance: how opaque the correction popups are, 0 (most transparent) … 1 (solid). Default
    /// `DS.popupOpacityDefault`, the standard glass. Sets `DS.popupOpacity`, read when a popup is drawn.
    @Published var popupOpacity: Double {
        didSet {
            DS.popupOpacity = popupOpacity
            PopupLook.shared.opacity = popupOpacity
            defaults.set(popupOpacity, forKey: Key.popupOpacity)
        }
    }

    /// Settings › Appearance: how curvy the wavy underline is, 0 (flattest, still wavy, the default) … 1
    /// (the full wave). Sets `DS.underlineCurve`, read when the underline overlay draws.
    @Published var underlineCurve: Double {
        didSet {
            DS.underlineCurve = underlineCurve
            defaults.set(underlineCurve, forKey: Key.underlineCurve)
            NotificationCenter.default.post(name: .underlineLookChanged, object: nil)
        }
    }

    /// The one cloud provider: DeepSeek.
    var cloudProvider: CloudProvider { .deepSeek }

    /// Provider raw value → model ID (a catalog ID or one the user typed). Missing means the provider's default.
    @Published var cloudModelIDs: [String: String] {
        didSet { defaults.set(cloudModelIDs, forKey: Key.cloudModelIDs) }
    }

    /// The privacy switch for online checks. Off: automatic and hotkey checks stay on this Mac; explicit document
    /// panel and paragraph-action buttons still require a key and remain user-initiated network requests.
    @Published var onlineChecksEnabled: Bool {
        didSet { defaults.set(onlineChecksEnabled, forKey: Key.onlineChecksEnabled) }
    }

    /// Remote Ollama server (e.g. over Tailscale). When on, Ollama is preferred for base and on-demand checks;
    /// never falls back silently to DeepSeek.
    @Published var ollamaEnabled: Bool {
        didSet { defaults.set(ollamaEnabled, forKey: Key.ollamaEnabled) }
    }

    @Published var ollamaBaseURL: String {
        didSet { defaults.set(ollamaBaseURL, forKey: Key.ollamaBaseURL) }
    }

    @Published var ollamaModel: String {
        didSet { defaults.set(ollamaModel, forKey: Key.ollamaModel) }
    }

    @Published var ollamaKeepAlive: String {
        didSet { defaults.set(ollamaKeepAlive, forKey: Key.ollamaKeepAlive) }
    }

    var validatedOllamaURL: URL? {
        let raw = ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    /// The onboarding window was finished or closed once. Until then a launch shows it.
    @Published var onboardingDone: Bool {
        didSet { defaults.set(onboardingDone, forKey: Key.onboardingDone) }
    }

    // All features are enabled, so the effective values are the stored settings.

    var effectivePopupStyle: PopupStyle { popupStyle }
    /// Respects explicit user check level (`.spelling` stays `.spelling`); caps `.full` to `.grammar` when Improve is off.
    var effectiveCheckLevel: CheckLevel {
        WritingPolicy.effectiveCheckLevel(stored: checkLevel, improve: improve)
    }
    var effectiveCasualMode: Bool { casualMode }
    var effectiveUnderlineAsYouType: Bool { underlineAsYouType }
    func effectiveAppMode(_ bundleID: String?) -> AppMode { appMode(bundleID) }

    /// Single resolved writing policy snapshot for a given app and optional text context.
    func policy(for bundleID: String?, text: String = "", ollamaUsable: Bool = false, hasDeepSeek: Bool = false,
                lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> WritingPolicy {
        WritingPolicy.resolve(
            bundleID: bundleID,
            text: text,
            storedAppModes: appModes,
            learnedCodeApps: codeLearning.learned,
            variant: englishVariant,
            storedCheckLevel: checkLevel,
            improve: improve,
            casualMode: casualMode,
            protectTokens: protectTokens,
            oxfordComma: oxfordComma,
            clarityOn: isCheckOn(.clarity),
            academicOn: isCheckOn(.academic),
            translationOn: true,
            ollamaEnabled: ollamaEnabled,
            ollamaUsable: ollamaUsable,
            onlineChecksEnabled: onlineChecksEnabled,
            hasDeepSeek: hasDeepSeek,
            lowPowerMode: lowPowerMode
        )
    }

    func cloudModel(for provider: CloudProvider) -> CloudModel {
        CloudCatalog.model(id: cloudModelIDs[provider.rawValue], provider: provider)
    }

    /// The DeepSeek model: it reviews next to Apple's model, or checks alone where Apple's model can't answer.
    var cloudModel: CloudModel { cloudModel(for: .deepSeek) }

    /// The remote/private half of dual mode. Public cloud DeepSeek requires `onlineChecksEnabled`;
    /// explicitly enabled private Ollama runs independently of the public cloud switch.
    var dualMode: Bool { onlineChecksEnabled || ollamaEnabled }

    /// The DeepSeek model dual mode uses.
    var dualModel: CloudModel { cloudModel }

    /// Paused in the popover = Off in Settings › Apps: one setting, shown in both places.
    func isPaused(_ bundleID: String?) -> Bool {
        appMode(bundleID) == .off
    }

    /// Popover › Pause in {App}: sets the app to Off (and lists it in Settings › Apps). Resume removes the
    /// choice, so the app is back on its default; an app that is Off by default is set to On.
    func setPaused(_ paused: Bool, bundleID: String, name: String? = nil) {
        if let name { noteChecked(bundleID: bundleID, name: name) }
        if paused {
            setAppMode(.off, bundleID: bundleID)
        } else if defaultMode(bundleID) == .off {
            setAppMode(.on, bundleID: bundleID)
        } else {
            resetAppMode(bundleID)
        }
    }

    /// The app's mode: the user's choice, else the built-in list's default, else learned Manual, else On.
    func appMode(_ bundleID: String?) -> AppMode {
        AppRules.mode(bundleID, stored: appModes, learned: codeLearning.learned)
    }

    /// The mode the app has without a choice of the user's.
    func defaultMode(_ bundleID: String?) -> AppMode {
        AppRules.defaultMode(bundleID, learned: codeLearning.learned)
    }

    /// The user's choice, kept for good (even when it equals the default): it wins over the built-in list and
    /// over learning, and only `resetAppMode` removes it.
    func setAppMode(_ mode: AppMode, bundleID: String) {
        if appModes[bundleID] != mode { appModes[bundleID] = mode }
    }

    /// Settings › Apps › Reset: drops the user's choice; the app is back on its default.
    func resetAppMode(_ bundleID: String) {
        if appModes[bundleID] != nil { appModes[bundleID] = nil }
    }

    /// The app is Off because of the built-in list (a password manager, a remote desktop), not by the user.
    func isOffByDefault(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return appModes[bundleID] == nil && defaultMode(bundleID) == .off
    }

    /// Why an app is skipped by default (Settings › Apps caption), or nil for an app that isn't.
    func skipReason(_ bundleID: String) -> String? {
        if let c = AppRules.category(of: bundleID) { return c.title }
        return codeLearning.isLearned(bundleID) ? String(localized: "Looks like a code editor") : nil
    }

    /// One field's verdict from the automatic check, for learned Manual. Counted only for apps that aren't on
    /// the built-in list and that the user never set a mode for. Returns true when the app was just learned.
    func noteField(bundleID: String, verdict: CodeDetector.Verdict, residualProse: Bool = false) -> Bool {
        guard appModes[bundleID] == nil, AppRules.category(of: bundleID) == nil,
              CodeAppLearner.isEvidence(verdict, residualProse: residualProse) else { return false }
        var l = codeLearning
        let learned = l.note(bundleID, verdict: verdict, residualProse: residualProse)
        if l != codeLearning { codeLearning = l }
        return learned
    }

    /// The automatic check may run in this app: the switch is on and the app is On or Casual (not Manual, not Off or
    /// paused).
    func autoCheckAllowed(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return effectiveUnderlineAsYouType && effectiveAppMode(bundleID).allowsAutoCheck
    }

    /// Casual mode for an app: set to Casual in Settings › Apps, or a chat app with the switch on.
    func isCasual(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return effectiveAppMode(bundleID) == .casual
            || (effectiveCasualMode && AppRules.chatApps.contains(bundleID))
    }

    /// What a check in `bundleID` uses (design_code.md §8.2, §8.4).
    func checkOptions(for bundleID: String?) -> CheckOptions {
        CheckOptions(variant: englishVariant, level: effectiveCheckLevel, casual: isCasual(bundleID), protectTokens: protectTokens,
                     oxfordComma: oxfordComma)
    }

    /// What picks the session's system prompt (prewarm, cloud, the pipelines).
    var promptChoice: PromptChoice {
        checkOptions(for: nil).prompt
    }

    /// Remembers an app the user checked in, for Settings › Apps.
    func noteChecked(bundleID: String, name: String) {
        if checkedApps[bundleID] != name { checkedApps[bundleID] = name }
    }
}
