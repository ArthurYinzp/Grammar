import Foundation

/// Dynamic writing context for an online review. The system prompt remains byte-identical for prefix caching;
/// these values go in the user message and in cache keys.
public struct AdvancedPromptContext: Hashable, Sendable {
    public var variant: EnglishVariant
    public var audience: String
    public var targetTone: String?
    public var citationStyle: String?
    /// Resolved `avoid -> prefer` rules and glossary terms from the user's style guide.
    public var styleRules: [String]
    /// The user's personal dictionary. These words must never be rewritten by an LLM suggestion.
    public var personalDictionary: [String]
    /// Detected writing domain (`.email`, `.academic`, `.chat`, etc.) passed into `<writing_context>` when non-general.
    public var domain: WritingDomain?
    /// The writer's own level; nil: not set, and the block is the same as without the setting.
    public var level: EnglishLevel?

    public init(variant: EnglishVariant = .us, audience: String = "", targetTone: String? = nil,
                citationStyle: String? = nil, styleRules: [String] = [], personalDictionary: [String] = [],
                domain: WritingDomain? = nil, level: EnglishLevel? = nil) {
        self.variant = variant
        self.audience = audience
        self.targetTone = targetTone
        self.citationStyle = citationStyle
        self.styleRules = styleRules
        self.personalDictionary = personalDictionary
        self.domain = domain
        self.level = level
    }

    /// Bounded context block appended before `<text>` in the user message. Limits keep a long style guide from
    /// crowding out the paragraph itself.
    public var promptBlock: String {
        var lines: [String] = []
        lines.append("Language variant: \(variant == .uk ? "British English" : "American English")")
        if let domain, domain != .general { lines.append("Writing domain: \(domain.rawValue)") }
        let a = audience.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty { lines.append("Audience: \(String(a.prefix(200)))") }
        if let level { lines.append(level.promptLines) }
        if let targetTone, !targetTone.isEmpty { lines.append("Target tone: \(targetTone)") }
        if let citationStyle, !citationStyle.isEmpty { lines.append("Citation style: \(citationStyle)") }
        let rules = styleRules.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(30)
        if !rules.isEmpty { lines.append("User style rules:\n" + rules.map { "- " + String($0.prefix(160)) }.joined(separator: "\n")) }
        let words = personalDictionary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(100)
        if !words.isEmpty { lines.append("Never rewrite these personal-dictionary words: " + words.joined(separator: ", ")) }
        return lines.isEmpty ? "" : "<writing_context>\n" + lines.joined(separator: "\n") + "\n</writing_context>\n"
    }
}
