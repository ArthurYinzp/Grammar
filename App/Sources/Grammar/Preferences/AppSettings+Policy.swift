import Foundation
import GrammarChecks
import GrammarCore

/// What the stored choices mean for a check. `WritingPolicy.resolve` (Core) is the one place that combines them.
extension AppSettings {
    /// Single resolved writing policy snapshot for a given app and optional text context.
    func policy(for bundleID: String?, text: String = "", hasDeepSeek: Bool = false,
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
            onlineChecksEnabled: onlineChecksEnabled,
            hasDeepSeek: hasDeepSeek,
            lowPowerMode: lowPowerMode
        )
    }

    /// What a check in `bundleID` uses (design_code.md §8.2, §8.4).
    func checkOptions(for bundleID: String?) -> CheckOptions { policy(for: bundleID).options }

    /// What picks the session's system prompt (prewarm, cloud, the pipelines).
    var promptChoice: PromptChoice {
        checkOptions(for: nil).prompt
    }

    /// What the checks read from the settings.
    var checkContext: CheckContext {
        CheckContext(variant: englishVariant, targetTone: targetTone, citationStyle: citationStyle,
                     styleGuide: StyleGuide.parse(styleGuideText),
                     audience: audience, rubric: rubricText,
                     personalDictionary: PersonalDictionary.parse(dictionaryText), level: englishLevel)
    }
}

/// Settings › Apps: which mode an app has, and why.
extension AppSettings {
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
        return underlineAsYouType && appMode(bundleID).allowsAutoCheck
    }

    /// Remembers an app the user checked in, for Settings › Apps.
    func noteChecked(bundleID: String, name: String) {
        if checkedApps[bundleID] != name { checkedApps[bundleID] = name }
    }
}
