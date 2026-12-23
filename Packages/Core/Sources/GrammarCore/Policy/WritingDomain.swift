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
        let authorYear = text.range(of: CitationPattern.authorYear, options: .regularExpression) != nil
        let numericCite = text.range(of: CitationPattern.numeric, options: .regularExpression) != nil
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
