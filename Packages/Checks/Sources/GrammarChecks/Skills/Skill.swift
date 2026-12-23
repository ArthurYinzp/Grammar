import CryptoKit
import Foundation
import GrammarCore

/// How one rule in a skill finds text. These are the three local detection classes of schema version 1:
/// literal phrases, canonical terms, and ICU regular expressions.
public enum SkillRuleKind: String, Codable, CaseIterable, Sendable {
    case phrase
    case term
    case regex
}

/// One editable skill file (`*.skill.json`). The app owns the engines; a skill owns only data.
public struct SkillDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var description: String
    public var category: String
    public var severity: FixSeverity?
    public var trigger: String
    public var priority: Int
    public var enabled: Bool
    public var rules: [SkillRule]

    public init(schemaVersion: Int = 1, id: String, name: String, description: String = "",
                category: String, severity: FixSeverity? = nil, trigger: String = "asYouType",
                priority: Int = 20, enabled: Bool = true, rules: [SkillRule]) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.severity = severity
        self.trigger = trigger
        self.priority = priority
        self.enabled = enabled
        self.rules = rules
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, description, category, severity, trigger, priority, enabled, rules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        category = try c.decode(String.self, forKey: .category)
        severity = try c.decodeIfPresent(FixSeverity.self, forKey: .severity)
        trigger = try c.decodeIfPresent(String.self, forKey: .trigger) ?? "asYouType"
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 20
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        rules = try c.decode([SkillRule].self, forKey: .rules)
    }
}

/// One replacement rule. Defaults follow the rule kind:
/// - `phrase`: case-insensitive, whole words, replacement keeps the original casing.
/// - `term`: case-insensitive, whole words, replacement uses the exact canonical spelling.
/// - `regex`: ICU pattern, case-sensitive unless `caseSensitive` is false.
///
/// Optional `before` and `after` ICU regexes are context guards. They do not change the marked range: a match is
/// kept only when `before` occurs in the preceding 160 characters and `after` occurs in the following 160
/// characters. `alternatives` are other replacements for the same match; the first two are retained as
/// alternatives by the check kernel.
public struct SkillRule: Codable, Equatable, Sendable {
    public var id: String
    public var type: SkillRuleKind
    public var find: String
    public var replace: String
    public var reason: String
    public var enabled: Bool
    public var caseSensitive: Bool
    public var preserveCase: Bool
    public var wholeWord: Bool
    public var canAutoApply: Bool
    public var dotMatchesNewlines: Bool
    public var anchorsMatchLines: Bool
    public var severity: FixSeverity?
    public var before: String?
    public var after: String?
    public var alternatives: [String]

    public init(id: String, type: SkillRuleKind, find: String, replace: String, reason: String,
                enabled: Bool = true, caseSensitive: Bool? = nil, preserveCase: Bool? = nil,
                wholeWord: Bool? = nil, canAutoApply: Bool = true, dotMatchesNewlines: Bool = false,
                anchorsMatchLines: Bool = false, severity: FixSeverity? = nil,
                before: String? = nil, after: String? = nil, alternatives: [String] = []) {
        self.id = id
        self.type = type
        self.find = find
        self.replace = replace
        self.reason = reason
        self.enabled = enabled
        self.caseSensitive = caseSensitive ?? (type == .regex)
        self.preserveCase = preserveCase ?? (type == .phrase)
        self.wholeWord = wholeWord ?? (type != .regex)
        self.canAutoApply = canAutoApply
        self.dotMatchesNewlines = dotMatchesNewlines
        self.anchorsMatchLines = anchorsMatchLines
        self.severity = severity
        self.before = before
        self.after = after
        self.alternatives = alternatives
    }

    enum CodingKeys: String, CodingKey {
        case id, type, find, replace, reason, enabled, caseSensitive, preserveCase, wholeWord
        case canAutoApply, dotMatchesNewlines, anchorsMatchLines, severity, before, after, alternatives
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let type = try c.decode(SkillRuleKind.self, forKey: .type)
        self.init(
            id: id, type: type,
            find: try c.decode(String.self, forKey: .find),
            replace: try c.decode(String.self, forKey: .replace),
            reason: try c.decode(String.self, forKey: .reason),
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
            caseSensitive: try c.decodeIfPresent(Bool.self, forKey: .caseSensitive),
            preserveCase: try c.decodeIfPresent(Bool.self, forKey: .preserveCase),
            wholeWord: try c.decodeIfPresent(Bool.self, forKey: .wholeWord),
            canAutoApply: try c.decodeIfPresent(Bool.self, forKey: .canAutoApply) ?? true,
            dotMatchesNewlines: try c.decodeIfPresent(Bool.self, forKey: .dotMatchesNewlines) ?? false,
            anchorsMatchLines: try c.decodeIfPresent(Bool.self, forKey: .anchorsMatchLines) ?? false,
            severity: try c.decodeIfPresent(FixSeverity.self, forKey: .severity),
            before: try c.decodeIfPresent(String.self, forKey: .before),
            after: try c.decodeIfPresent(String.self, forKey: .after),
            alternatives: try c.decodeIfPresent([String].self, forKey: .alternatives) ?? [])
    }
}

public struct SkillValidationError: LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A skill that passed schema, identifier, category and regular-expression validation.
public struct SkillDefinition: Equatable, Sendable {
    public let document: SkillDocument
    public let sourceURL: URL?
    public let category: FixCategory
    public let severity: FixSeverity
    public let trigger: CheckTrigger
    /// Hashes the normalized document, so editing a rule invalidates `CheckRunner`'s paragraph cache even when
    /// the skill ID did not change.
    public let fingerprint: String
    /// Every rule's matcher, compiled once at load time. Reused by every paragraph check without recompiling.
    let compiledRules: [CompiledSkillRule]

    public init(document: SkillDocument, sourceURL: URL? = nil) throws {
        guard document.schemaVersion == 1 else {
            throw SkillValidationError("schemaVersion must be 1 (found \(document.schemaVersion)).")
        }
        let id = document.id
        let validID = id.range(of: #"^[a-z0-9][a-z0-9._-]{1,63}$"#, options: .regularExpression) != nil
        guard validID else {
            throw SkillValidationError("id must be 2–64 lowercase letters, digits, dots, underscores or hyphens.")
        }
        guard !document.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillValidationError("name cannot be empty.")
        }
        guard let category = FixCategory(rawValue: document.category) else {
            throw SkillValidationError(
                "Unknown category “\(document.category)”. Use one of: "
                    + FixCategory.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        guard let trigger = CheckTrigger(rawValue: document.trigger) else {
            throw SkillValidationError("trigger must be “asYouType” or “onDemand”.")
        }
        guard !document.rules.isEmpty else {
            throw SkillValidationError("rules cannot be empty.")
        }

        var ids = Set<String>()
        var compiled: [CompiledSkillRule] = []
        for (index, rule) in document.rules.enumerated() {
            let label = rule.id.isEmpty ? "Rule \(index + 1)" : "Rule “\(rule.id)”"
            guard !rule.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SkillValidationError("Rule \(index + 1) needs an id.")
            }
            guard ids.insert(rule.id).inserted else {
                throw SkillValidationError("\(label) uses a duplicate rule id.")
            }
            let find = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !find.isEmpty else { throw SkillValidationError("\(label): find cannot be empty.") }
            guard !rule.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SkillValidationError("\(label): reason cannot be empty.")
            }
            do {
                compiled.append(try CompiledSkillRule(rule: rule))
            } catch {
                if rule.type == .regex {
                    throw SkillValidationError("\(label): invalid regex: \(error.localizedDescription)")
                }
                throw SkillValidationError("\(label): could not compile matcher: \(error.localizedDescription)")
            }
            if rule.type != .regex, find == rule.replace, rule.caseSensitive {
                throw SkillValidationError("\(label): find and replace are identical.")
            }
        }

        self.document = document
        self.sourceURL = sourceURL
        self.category = category
        self.severity = document.severity ?? FixSeverity.defaultSeverity(for: category)
        self.trigger = trigger
        self.fingerprint = Self.fingerprint(of: document)
        self.compiledRules = compiled
    }

    public var checkID: CheckID { CheckID(rawValue: "skill." + document.id) }
    public var check: SkillCheck { SkillCheck(definition: self) }

    public static func == (lhs: SkillDefinition, rhs: SkillDefinition) -> Bool {
        lhs.document == rhs.document && lhs.sourceURL == rhs.sourceURL
    }

    private static func fingerprint(of document: SkillDocument) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(document)) ?? Data(document.id.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The executable form of a validated skill. It is a paragraph check, so `CheckRunner` caches it per paragraph
/// and the standard protected-token rules apply automatically.
public struct SkillCheck: ParagraphCheck, Sendable {
    public let definition: SkillDefinition

    public init(definition: SkillDefinition) { self.definition = definition }

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: definition.checkID, output: .findings, scope: .paragraph,
                        trigger: definition.trigger, engine: .rules, privacy: .staysOnMac,
                        priority: definition.document.priority)
    }

    public var cacheKey: String { definition.checkID.rawValue + ":" + definition.fingerprint }

    public func runParagraph(_ paragraph: String, context: CheckContext) async throws -> CheckOutput {
        CheckOutput(findings: ruleFindings(in: paragraph))
    }

    /// Synchronous matching used by the paragraph runner and offline evaluation.
    public func ruleFindings(in paragraph: String) -> [Finding] {
        var findings: [Finding] = []
        for compiled in definition.compiledRules where compiled.rule.enabled {
            let rule = compiled.rule
            for match in compiled.matches(in: paragraph) where match.original != match.replacement {
                findings.append(Finding(
                    edit: Edit(range: match.range, original: match.original, replacement: match.replacement),
                    category: definition.category,
                    reason: rule.reason,
                    check: descriptor.id,
                    ruleID: definition.document.id + "/" + rule.id,
                    severity: rule.severity ?? definition.severity,
                    confidence: 1,
                    alternatives: match.alternatives,
                    canAutoApply: rule.canAutoApply))
            }
        }
        // Rules are listed from most to least specific by the author; listing order breaks ties on overlap.
        return CheckRunner.merge([(descriptor.priority, findings)])
    }
}

struct SkillMatch: Equatable {
    var range: NSRange
    var original: String
    var replacement: String
    var alternatives: [String] = []
}

/// An immutable rule plus its compiled expression. `NSRegularExpression` is thread-safe after construction,
/// so this can cross actor boundaries with the rest of `SkillCheck`.
struct CompiledSkillRule: @unchecked Sendable {
    let rule: SkillRule
    private let expression: NSRegularExpression
    private let before: NSRegularExpression?
    private let after: NSRegularExpression?

    init(rule: SkillRule) throws {
        self.rule = rule
        switch rule.type {
        case .phrase, .term:
            let escaped = NSRegularExpression.escapedPattern(for: rule.find)
                .replacingOccurrences(of: " ", with: "\\s+")
                .replacingOccurrences(of: "'", with: "['’]")
            let pattern = rule.wholeWord
                ? "(?<![\\p{L}\\p{N}_\\-])\(escaped)(?![\\p{L}\\p{N}_\\-])"
                : escaped
            let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
            expression = try NSRegularExpression(pattern: pattern, options: options)
        case .regex:
            var options: NSRegularExpression.Options = []
            if !rule.caseSensitive { options.insert(.caseInsensitive) }
            if rule.dotMatchesNewlines { options.insert(.dotMatchesLineSeparators) }
            if rule.anchorsMatchLines { options.insert(.anchorsMatchLines) }
            expression = try NSRegularExpression(pattern: rule.find, options: options)
        }
        before = try rule.before.map { try NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        after = try rule.after.map { try NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }

    func matches(in text: String) -> [SkillMatch] {
        let ns = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            if let before {
                let start = max(0, m.range.location - 160)
                let context = ns.substring(with: NSRange(location: start, length: m.range.location - start))
                guard before.firstMatch(in: context, range: NSRange(location: 0, length: (context as NSString).length)) != nil
                else { return nil }
            }
            if let after {
                let start = NSMaxRange(m.range)
                let length = min(160, ns.length - start)
                let context = ns.substring(with: NSRange(location: start, length: length))
                guard after.firstMatch(in: context, range: NSRange(location: 0, length: (context as NSString).length)) != nil
                else { return nil }
            }
            if rule.type != .regex, Self.isQuoted(m.range, in: ns) { return nil }
            let original = ns.substring(with: m.range)
            var replacement: String
            switch rule.type {
            case .phrase, .term:
                replacement = rule.preserveCase ? PhraseRule.cased(rule.replace, like: original) : rule.replace
            case .regex:
                replacement = expression.replacementString(for: m, in: text, offset: 0, template: rule.replace)
            }
            if rule.type == .regex, rule.preserveCase {
                replacement = PhraseRule.cased(replacement, like: original)
            }
            var alternatives: [String] = []
            for value in rule.alternatives {
                let raw = rule.type == .regex
                    ? expression.replacementString(for: m, in: text, offset: 0, template: value)
                    : value
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != replacement, trimmed != original else { continue }
                let cased = rule.preserveCase ? PhraseRule.cased(trimmed, like: original) : trimmed
                if cased != replacement, !alternatives.contains(cased), alternatives.count < 2 { alternatives.append(cased) }
            }
            guard rule.type != .regex else {
                return SkillMatch(range: m.range, original: original, replacement: replacement, alternatives: alternatives)
            }
            replacement = Self.apostrophes(replacement, like: original, in: text)
            alternatives = alternatives.map { Self.apostrophes($0, like: original, in: text) }
            return Self.withArticle(SkillMatch(range: m.range, original: original, replacement: replacement,
                                               alternatives: alternatives), in: ns)
        }
    }

    /// A phrase alone between quotation marks is being talked about (“could of” is wrong), not used.
    private static func isQuoted(_ r: NSRange, in ns: NSString) -> Bool {
        guard r.location > 0, NSMaxRange(r) < ns.length else { return false }
        let open = ns.substring(with: NSRange(location: r.location - 1, length: 1))
        let close = ns.substring(with: NSRange(location: NSMaxRange(r), length: 1))
        return ["\"": "\"", "“": "”", "'": "'", "‘": "’"][open] == close
    }

    /// The replacement with the apostrophe the match, or else the text, uses.
    private static func apostrophes(_ s: String, like original: String, in text: String) -> String {
        guard s.contains("'") else { return s }
        let curly = original.contains("’") || (!original.contains("'") && text.contains("’") && !text.contains("'"))
        return curly ? s.replacingOccurrences(of: "'", with: "’") : s
    }

    private static let articleRE = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}'’\\-])(an?)(\\s+)$", options: [.caseInsensitive])
    /// Words that start with a vowel letter and a “y” or “w” sound: a university, a user, a unanimous vote, a European, a one-off.
    private static let consonantSoundRE = try! NSRegularExpression(pattern: "^(?:eu|ewe|ones?$|once$|oneself$|ouija|"
        // uni-: not the “un” of unimportant, uninteresting, unidentified, unironic.
        + "u(?:ni(?!n|m(?!od)|dent|dio|deal|deol|ssu|ron|llu|rrig)|nanim(?!at)|nary$|nesco$"
        + "|s[aeu]|t[eio]|tah$|biq|r[aeiou]|v|k|gand|fo|lys))")
    private static let vowelSoundRE = try! NSRegularExpression(pattern: "^(?:[aeiou]|hour|heir|honest|honou?r)")
    /// Abbreviations read letter by letter although they hold a vowel. Those without one (NHS, HTML) need no list.
    private static let spelledOut: Set<String> = [
        "MRI", "FBI", "HIV", "RNA", "LED", "MIT", "MBA", "NIH", "NGO", "MSc", "MEP", "SEO", "SOS", "FDA", "HIIT", "EU", "EUR",
        "UK", "US", "USA", "USB", "USD", "UN", "UI", "UX", "URL", "URI", "UFO", "UTC", "UCL", "UAE", "UV",
    ]
    /// Read as a word by many (“sequel”).
    private static let ambiguous: Set<String> = ["SQL"]
    /// Letters whose own name starts with a vowel sound: an F, an MRI, an X-ray.
    private static let vowelNamed: Set<Character> = ["a", "e", "f", "h", "i", "l", "m", "n", "o", "r", "s", "x"]

    /// Whether “an” goes before `s`. By sound, not by letter: an hour, a user, an MRI, a UK firm.
    static func startsWithVowelSound(_ s: String) -> Bool {
        let start = s.drop { !$0.isLetter && !$0.isNumber }
        let digits = start.prefix { $0.isNumber }
        // eight, eighteen, eighty, eleven
        if !digits.isEmpty { return digits.hasPrefix("8") || digits == "11" || digits == "18" }
        let word = String(start.prefix { $0.isLetter })
        let l = word.lowercased()
        guard let first = l.first else { return false }
        if word.count == 1 || isSpelledOut(word) { return vowelNamed.contains(first) }
        let all = NSRange(location: 0, length: (l as NSString).length)
        return consonantSoundRE.firstMatch(in: l, range: all) == nil && vowelSoundRE.firstMatch(in: l, range: all) != nil
    }

    private static func isSpelledOut(_ word: String) -> Bool {
        // MRIs, URLs
        let w = word.count > 2 && word.hasSuffix("s") ? String(word.dropLast()) : word
        if spelledOut.contains(w) { return true }
        // Capitals alone say nothing (a whole text may be in capitals), but no word goes without a vowel.
        return (2...5).contains(w.count) && w == w.uppercased() && !w.contains { "AEIOUY".contains($0) } && !ambiguous.contains(w)
    }

    /// “an end result” → “a result”: when the new wording, or one of its alternatives, needs the other article, the article
    /// is part of the fix and each wording brings its own.
    private static func withArticle(_ m: SkillMatch, in ns: NSString) -> SkillMatch {
        let start = max(0, m.range.location - 12)
        let lead = NSRange(location: start, length: m.range.location - start)
        guard let a = articleRE.firstMatch(in: ns as String, range: lead), !m.replacement.isEmpty else { return m }
        let article = ns.substring(with: a.range(at: 1)), space = ns.substring(with: a.range(at: 2))
        func fitted(_ s: String) -> String {
            let first = String(article.prefix(1))
            return first + (startsWithVowelSound(s) ? (first == "A" && article == "AN" ? "N" : "n") : "") + space + s
        }
        guard ([m.replacement] + m.alternatives).contains(where: { startsWithVowelSound($0) != (article.count == 2) }) else { return m }
        let range = NSRange(location: a.range.location, length: NSMaxRange(m.range) - a.range.location)
        return SkillMatch(range: range, original: ns.substring(with: range), replacement: fitted(m.replacement),
                          alternatives: m.alternatives.map(fitted))
    }
}
