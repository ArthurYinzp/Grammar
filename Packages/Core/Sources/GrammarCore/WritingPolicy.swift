import Foundation

/// Detected or user-chosen writing domain used to tune default policy without altering frozen system prompts.
public enum WritingDomain: String, CaseIterable, Sendable, Codable {
    case general
    case email
    case academic
    case chat
    case code

    public var title: String {
        switch self {
        case .general: String(localized: "General")
        case .email: String(localized: "Email")
        case .academic: String(localized: "Academic")
        case .chat: String(localized: "Chat")
        case .code: String(localized: "Code")
        }
    }

    /// Infers a sensible default domain from a macOS bundle ID and optional text signals.
    public static func detect(bundleID: String?, text: String = "") -> WritingDomain {
        if let id = bundleID {
            if AppRules.category(of: id) == .code { return .code }
            if AppRules.chatApps.contains(id) { return .chat }
            if AppRules.emailApps.contains(id) { return .email }
            if AppRules.academicApps.contains(id) { return .academic }
        }
        if !text.isEmpty {
            if looksLikeEmailStructure(text) { return .email }
            if looksLikeAcademicStructure(text) { return .academic }
        }
        return .general
    }

    /// Lightweight structural check for academic writing (in-text citations, academic section headings, or
    /// research prose signals) so general editors like Notes, Pages, Word or Obsidian can adapt automatically.
    public static func looksLikeAcademicStructure(_ text: String) -> Bool {
        guard text.utf16.count >= 40 else { return false }
        let authorYear = text.range(
            of: #"\([A-Z][A-Za-z\-]+(?:\s+(?:and|&)\s+[A-Z][A-Za-z\-]+|\s+et\s+al\.?)?,?\s+(?:19|20)\d{2}[a-z]?(?:,\s*pp?\.\s*\d+(?:-\d+)?)?\)"#,
            options: .regularExpression) != nil
        let numericCite = text.range(of: #"\[\d+(?:\s*[-,;]\s*\d+)*\]"#, options: .regularExpression) != nil
        let etAl = text.range(of: #"\bet\s+al\."#, options: [.regularExpression, .caseInsensitive]) != nil
        let heading = text.range(
            of: #"(?im)^\s*(abstract|introduction|literature\s+review|methodology|methods|results|discussion|conclusion|references|bibliography)\s*$"#,
            options: .regularExpression) != nil
        let statCue = text.range(
            of: #"(?i)\b(statistically\s+significant|hypothesis|empirical|p\s*[<≤=]\s*0?\.\d+|standard\s+deviation|regression\s+analysis|methodology|dissertation|thesis)\b"#,
            options: .regularExpression) != nil
        let signalCount = [authorYear, numericCite, etAl, heading, statCue].filter { $0 }.count
        return authorYear || etAl || signalCount >= 2
    }

    /// Lightweight structural check for email drafts/replies (Subject line, greeting+sign-off, or quoted reply header).
    public static func looksLikeEmailStructure(_ text: String) -> Bool {
        let lower = text.lowercased()
        let hasSubject = lower.range(of: #"(?m)^\s*subject\s*:"#, options: .regularExpression) != nil
        let hasGreeting = lower.range(
            of: #"(?m)^\s*(hi|hello|hey|dear|good\s+(morning|afternoon|evening))\b"#,
            options: .regularExpression) != nil
        let hasClosing = lower.range(
            of: #"(?m)^\s*(best|kind\s+regards|regards|warm\s+regards|sincerely|cheers|thanks|thank\s+you|yours\s+(truly|sincerely|faithfully))\s*[,!.]?\s*$"#,
            options: .regularExpression) != nil
        let hasReplyHeader = lower.range(
            of: #"(?m)^\s*(on\s+.{3,80}\s+wrote:|from:\s+\S+|>\s+\S+)"#,
            options: .regularExpression) != nil
        return (hasSubject && (hasGreeting || hasClosing)) || (hasGreeting && hasClosing) || hasReplyHeader
    }
}

/// How remote/private LLM review may run, cleanly separating self-hosted Ollama from public cloud DeepSeek.
public enum RemoteReviewMode: Equatable, Sendable {
    /// Neither remote nor private reviewer is enabled or usable.
    case off
    /// Private self-hosted Ollama server (explicitly opted in via `ollamaEnabled`).
    case ollama
    /// Public cloud provider (requires `onlineChecksEnabled` and saved API key).
    case cloud
}

/// Power-aware runtime budget for checking without losing accuracy on visible text.
public struct PowerPolicy: Equatable, Sendable {
    public var lowPowerMode: Bool
    /// Typing pause debounce before automatic checks start.
    public var debounceMilliseconds: Int
    /// Maximum concurrent local/pipeline lanes.
    public var pipelineLanes: Int
    /// Maximum concurrent remote review lanes.
    public var remoteLanes: Int
    /// Maximum character budget for automatic checks (manual checks always check full scope).
    public var autoMaxLength: Int

    public static func resolve(lowPowerMode: Bool, isOllama: Bool) -> PowerPolicy {
        if lowPowerMode {
            return PowerPolicy(
                lowPowerMode: true,
                debounceMilliseconds: 900,
                pipelineLanes: 1,
                remoteLanes: 1,
                autoMaxLength: 8_000
            )
        }
        return PowerPolicy(
            lowPowerMode: false,
            debounceMilliseconds: isOllama ? 650 : 450,
            pipelineLanes: isOllama ? 1 : 2,
            remoteLanes: isOllama ? 1 : 4,
            autoMaxLength: isOllama ? 12_000 : 20_000
        )
    }
}

/// Immutable resolved policy for one check pass. Single source of truth replacing scattered double-gates.
public struct WritingPolicy: Equatable, Sendable {
    public var appMode: AppMode
    public var domain: WritingDomain
    public var options: CheckOptions
    public var improve: Bool
    public var remoteMode: RemoteReviewMode
    public var advancedKinds: Set<AdvancedFixKind>
    public var includeAIRate: Bool
    public var allowClarity: Bool
    public var allowAcademic: Bool
    public var allowTranslation: Bool
    public var power: PowerPolicy

    /// Resolves the effective check level, respecting the user's explicit choice (e.g. `.spelling` stays `.spelling`).
    /// When `improve` is off and the user selected `.full`, cap to `.grammar` so improvement suggestions stay off.
    public static func effectiveCheckLevel(stored: CheckLevel, improve: Bool) -> CheckLevel {
        switch stored {
        case .spelling: return .spelling
        case .grammar: return .grammar
        case .full: return improve ? .full : .grammar
        }
    }

    /// Resolves whether a private Ollama server or public cloud provider should run.
    /// Private Ollama is explicitly controlled by `ollamaEnabled` (never silently falls back to DeepSeek).
    /// Public cloud DeepSeek requires both `onlineChecksEnabled` and `hasDeepSeek`.
    public static func resolveRemoteMode(
        ollamaEnabled: Bool,
        ollamaUsable: Bool,
        onlineChecksEnabled: Bool,
        hasDeepSeek: Bool
    ) -> RemoteReviewMode {
        if ollamaEnabled { return ollamaUsable ? .ollama : .off }
        if onlineChecksEnabled && hasDeepSeek { return .cloud }
        return .off
    }

    /// Single gating function for `AdvancedFixKind` — used by BOTH prompt assembly and post-filtering.
    public static func enabledAdvancedKinds(
        level: CheckLevel,
        improve: Bool,
        clarityOn: Bool,
        academicOn: Bool,
        translationOn: Bool = true,
        domain: WritingDomain = .general,
        casual: Bool = false
    ) -> Set<AdvancedFixKind> {
        // Spelling-only mode suppresses complex grammar and style rewrites from the reviewer.
        if level == .spelling {
            return translationOn ? [.translation] : []
        }
        var kinds: Set<AdvancedFixKind> = [.grammar]
        if translationOn { kinds.insert(.translation) }
        if improve && level == .full {
            if clarityOn {
                kinds.insert(.clarity)
                kinds.insert(.longSentence)
            }
            // In casual chat apps, suppress academic-formality rewrites automatically.
            if academicOn && !(domain == .chat && casual) {
                kinds.insert(.academic)
            }
        }
        return kinds
    }

    /// True when `kind` is allowed under this resolved policy.
    public func allows(_ kind: AdvancedFixKind) -> Bool {
        advancedKinds.contains(kind)
    }

    public static func resolve(
        bundleID: String?,
        text: String = "",
        storedAppModes: [String: AppMode],
        learnedCodeApps: Set<String>,
        variant: EnglishVariant,
        storedCheckLevel: CheckLevel,
        improve: Bool,
        casualMode: Bool,
        protectTokens: Bool,
        oxfordComma: Bool,
        clarityOn: Bool,
        academicOn: Bool,
        translationOn: Bool = true,
        ollamaEnabled: Bool,
        ollamaUsable: Bool,
        onlineChecksEnabled: Bool,
        hasDeepSeek: Bool,
        lowPowerMode: Bool = false
    ) -> WritingPolicy {
        let mode = AppRules.mode(bundleID, stored: storedAppModes, learned: learnedCodeApps)
        let domain = WritingDomain.detect(bundleID: bundleID, text: text)
        let casual = mode == .casual || (casualMode && (bundleID.map { AppRules.chatApps.contains($0) } ?? false))
        let level = effectiveCheckLevel(stored: storedCheckLevel, improve: improve)
        let options = CheckOptions(
            variant: variant,
            level: level,
            casual: casual,
            protectTokens: protectTokens,
            oxfordComma: oxfordComma
        )
        let remote = resolveRemoteMode(
            ollamaEnabled: ollamaEnabled,
            ollamaUsable: ollamaUsable,
            onlineChecksEnabled: onlineChecksEnabled,
            hasDeepSeek: hasDeepSeek
        )
        let kinds = enabledAdvancedKinds(
            level: level,
            improve: improve,
            clarityOn: clarityOn,
            academicOn: academicOn,
            translationOn: translationOn,
            domain: domain,
            casual: casual
        )
        let includeAIRate = improve && level == .full && domain != .chat && domain != .code
        let power = PowerPolicy.resolve(lowPowerMode: lowPowerMode, isOllama: remote == .ollama)
        return WritingPolicy(
            appMode: mode,
            domain: domain,
            options: options,
            improve: improve,
            remoteMode: remote,
            advancedKinds: kinds,
            includeAIRate: includeAIRate,
            allowClarity: kinds.contains(.clarity),
            allowAcademic: kinds.contains(.academic),
            allowTranslation: kinds.contains(.translation),
            power: power
        )
    }
}
