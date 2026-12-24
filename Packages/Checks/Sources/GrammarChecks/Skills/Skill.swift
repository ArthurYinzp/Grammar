import CryptoKit
import Foundation
import GrammarCore

/// How one rule in a skill finds text: a literal phrase, a canonical term, an ICU regular expression, a list of words
/// with their corrections, or “a” / “an” by the sound of the next word.
public enum SkillRuleKind: String, Codable, CaseIterable, Sendable {
    case phrase
    case term
    case regex
    case words
    case article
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
    /// Named pieces of regular expressions: `{{NAME}}` in a rule's `find`, `before` or `after` stands for the text here.
    public var define: [String: String]
    public var rules: [SkillRule]

    public init(schemaVersion: Int = 1, id: String, name: String, description: String = "",
                category: String, severity: FixSeverity? = nil, trigger: String = "asYouType",
                priority: Int = 20, enabled: Bool = true, define: [String: String] = [:], rules: [SkillRule]) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.severity = severity
        self.trigger = trigger
        self.priority = priority
        self.enabled = enabled
        self.define = define
        self.rules = rules
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, description, category, severity, trigger, priority, enabled, define, rules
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
        define = try c.decodeIfPresent([String: String].self, forKey: .define) ?? [:]
        rules = try c.decode([SkillRule].self, forKey: .rules)
    }
}

/// One replacement rule. Defaults follow the rule kind:
/// - `phrase`: case-insensitive, whole words, replacement keeps the original casing.
/// - `term`: case-insensitive, whole words, replacement uses the exact canonical spelling.
/// - `regex`: ICU pattern, case-sensitive unless `caseSensitive` is false.
/// - `words`: many phrases with their corrections (`words`) that share the reason and the context guards. In a list
///   without guards every entry has its own rule ID (`skill/entry`), so it can be turned off alone. `%@` in the reason
///   is the correction.
/// - `article`: “a” or “an” that doesn't fit the sound of the next word; `find` is a regex for that word.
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
    public var words: [String: String]
    /// IDs of earlier rules this one took over ("pack/rule" for one of another pack): a user who turned one off keeps it off.
    public var formerIDs: [String]
    /// Lower-case words, one of which is always in a match: the rule is skipped for a text without any of them.
    public var needs: [String]

    public init(id: String, type: SkillRuleKind, find: String = "", replace: String = "", reason: String,
                enabled: Bool = true, caseSensitive: Bool? = nil, preserveCase: Bool? = nil,
                wholeWord: Bool? = nil, canAutoApply: Bool = true, dotMatchesNewlines: Bool = false,
                anchorsMatchLines: Bool = false, severity: FixSeverity? = nil,
                before: String? = nil, after: String? = nil, alternatives: [String] = [],
                words: [String: String] = [:], formerIDs: [String] = [], needs: [String] = []) {
        self.id = id
        self.type = type
        self.find = find
        self.replace = replace
        self.reason = reason
        self.enabled = enabled
        self.caseSensitive = caseSensitive ?? (type == .regex)
        self.preserveCase = preserveCase ?? (type == .phrase || type == .words)
        self.wholeWord = wholeWord ?? (type != .regex)
        self.canAutoApply = canAutoApply
        self.dotMatchesNewlines = dotMatchesNewlines
        self.anchorsMatchLines = anchorsMatchLines
        self.severity = severity
        self.before = before
        self.after = after
        self.alternatives = alternatives
        self.words = words
        self.formerIDs = formerIDs
        self.needs = needs
    }

    /// Whether the rule's entries are listed as rules of their own.
    var isPlainWordList: Bool { type == .words && before == nil && after == nil }

    /// The ID of one entry of a plain word list.
    static func wordID(_ word: String) -> String { word.lowercased().replacingOccurrences(of: " ", with: "-") }

    enum CodingKeys: String, CodingKey {
        case id, type, find, replace, reason, enabled, caseSensitive, preserveCase, wholeWord
        case canAutoApply, dotMatchesNewlines, anchorsMatchLines, severity, before, after, alternatives, words, formerIDs, needs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let type = try c.decode(SkillRuleKind.self, forKey: .type)
        self.init(
            id: id, type: type,
            find: type == .words ? "" : try c.decode(String.self, forKey: .find),
            replace: type == .words || type == .article ? "" : try c.decode(String.self, forKey: .replace),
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
            alternatives: try c.decodeIfPresent([String].self, forKey: .alternatives) ?? [],
            words: type == .words ? try c.decode([String: String].self, forKey: .words) : [:],
            formerIDs: try c.decodeIfPresent([String].self, forKey: .formerIDs) ?? [],
            needs: try c.decodeIfPresent([String].self, forKey: .needs) ?? [])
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
            guard rule.type == .words || !find.isEmpty else { throw SkillValidationError("\(label): find cannot be empty.") }
            if rule.type == .words, rule.words.isEmpty || rule.words.contains(where: { $0.key.isEmpty || $0.key == $0.value }) {
                throw SkillValidationError("\(label): words needs entries that change something.")
            }
            guard !rule.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SkillValidationError("\(label): reason cannot be empty.")
            }
            do {
                compiled.append(try CompiledSkillRule(rule: rule, define: document.define))
            } catch {
                if rule.type == .regex || rule.type == .article {
                    throw SkillValidationError("\(label): invalid regex: \(error.localizedDescription)")
                }
                throw SkillValidationError("\(label): could not compile matcher: \(error.localizedDescription)")
            }
            if rule.type == .phrase || rule.type == .term, find == rule.replace, rule.caseSensitive {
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

    /// Earlier rule IDs with the ID of the rule that took each over.
    public var formerRuleIDs: [String: String] {
        Dictionary(document.rules.flatMap { rule in
            rule.formerIDs.map { former -> (String, String) in
                let entry = former.split(separator: "/").last.map(String.init) ?? former
                let isEntry = rule.isPlainWordList && rule.words.keys.contains { SkillRule.wordID($0) == entry }
                return (former.contains("/") ? former : document.id + "/" + former, document.id + "/" + (isEntry ? entry : rule.id))
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The IDs findings can carry, without those of rules that are off.
    public var ruleIDs: Set<String> {
        document.rules.filter(\.enabled).reduce(into: []) { $0.formUnion(check.findingIDs(ofRule: document.id + "/" + $1.id)) }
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

    /// The rule IDs findings of `rule` ("pack/rule") carry: its own, or one per entry of a plain word list.
    public func findingIDs(ofRule rule: String) -> Set<String> {
        let pack = definition.document.id
        guard let r = definition.document.rules.first(where: { pack + "/" + $0.id == rule }), r.isPlainWordList else { return [rule] }
        return Set(r.words.keys.map { pack + "/" + SkillRule.wordID($0) })
    }

    /// Synchronous matching used by the paragraph runner and offline evaluation.
    public func ruleFindings(in paragraph: String) -> [Finding] {
        var findings: [Finding] = []
        let words = SkillWords.of(paragraph)
        for compiled in definition.compiledRules where compiled.rule.enabled {
            let rule = compiled.rule
            for match in compiled.matches(in: paragraph, words: words) where match.original != match.replacement {
                findings.append(Finding(
                    edit: Edit(range: match.range, original: match.original, replacement: match.replacement),
                    category: definition.category,
                    reason: rule.type == .words ? rule.reason.replacingOccurrences(of: "%@", with: match.replacement) : rule.reason,
                    check: descriptor.id,
                    ruleID: definition.document.id + "/" + (match.wordID ?? rule.id),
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
    /// The entry of a plain word list that matched.
    var wordID: String?
}

/// The words of a paragraph, split once for all rules of a skill: word lists are looked up here, and a phrase is searched
/// for only when its first word is in the text.
final class SkillWords: Sendable {
    struct Word: Sendable {
        let range: NSRange
        /// As written, but with a straight apostrophe.
        let text: String
        /// Lower case, with a straight apostrophe.
        let key: String
        /// Not part of a longer token such as `pre-word`, `word_2` or `word1`.
        let standsAlone: Bool
    }
    let all: [Word]
    /// Every run of letters in lower case, and the parts of words with an apostrophe.
    let present: Set<String>

    /// All skills look at the same paragraph one after the other.
    static func of(_ text: String) -> SkillWords {
        if let known = recent.object(forKey: text as NSString) { return known }
        let words = SkillWords(text)
        recent.setObject(words, forKey: text as NSString)
        return words
    }

    nonisolated(unsafe) private static let recent: NSCache<NSString, SkillWords> = {
        let cache = NSCache<NSString, SkillWords>()
        cache.countLimit = 32
        return cache
    }()

    private init(_ text: String) {
        let u = Array(text.utf16)
        func isLetter(_ c: UInt16) -> Bool {
            if c < 128 { return (c | 32) >= 97 && (c | 32) <= 122 }
            return Unicode.Scalar(c)?.properties.isAlphabetic ?? false
        }
        func isMark(_ c: UInt16) -> Bool { c == 39 || c == 0x2019 }
        func joins(_ i: Int) -> Bool {
            guard u.indices.contains(i) else { return false }
            return isLetter(u[i]) || (48...57).contains(u[i]) || u[i] == 95 || u[i] == 45
        }
        var all: [Word] = [], present = Set<String>()
        var i = 0
        while i < u.count {
            guard isLetter(u[i]) else { i += 1; continue }
            let start = i
            var hasMark = false
            while i < u.count, isLetter(u[i]) || (isMark(u[i]) && i + 1 < u.count && isLetter(u[i + 1])) {
                if isMark(u[i]) { hasMark = true }
                i += 1
            }
            var word = String(decoding: u[start..<i], as: UTF16.self)
            if hasMark { word = word.replacingOccurrences(of: "’", with: "'") }
            let key = word.lowercased()
            if hasMark {
                key.split(separator: "'").forEach { present.insert(String($0)) }
            } else {
                present.insert(key)
            }
            all.append(Word(range: NSRange(location: start, length: i - start), text: word, key: key,
                            standsAlone: !joins(start - 1) && !joins(i)))
        }
        self.all = all
        self.present = present
    }
}

/// An immutable rule plus its compiled expression. `NSRegularExpression` is thread-safe after construction,
/// so this can cross actor boundaries with the rest of `SkillCheck`.
struct CompiledSkillRule: @unchecked Sendable {
    let rule: SkillRule
    /// Nil for a `words` rule, which is looked up word by word.
    private let expression: NSRegularExpression?
    private let before: NSRegularExpression?
    private let after: NSRegularExpression?

    /// The corrections of a `words` rule by `key(_:)` of the wrong form.
    private let words: [String: String]
    /// The entries of several words by their first word in lower case, the longest first.
    private let phrases: [String: [[String]]]
    /// The first word of a phrase, in lower case: without it in the text the phrase can't be there.
    private let firstWord: String?

    init(rule: SkillRule, define: [String: String] = [:]) throws {
        self.rule = rule
        func expanded(_ pattern: String) -> String {
            define.reduce(pattern) { $0.replacingOccurrences(of: "{{\($1.key)}}", with: $1.value) }
        }
        func literal(_ s: String) -> String {
            NSRegularExpression.escapedPattern(for: s)
                .replacingOccurrences(of: " ", with: "\\s+")
                .replacingOccurrences(of: "'", with: "['’]")
        }
        func whole(_ pattern: String) -> String { "(?<![\\p{L}\\p{N}_\\-])(?:\(pattern))(?![\\p{L}\\p{N}_\\-])" }
        let caseless: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
        switch rule.type {
        case .phrase, .term:
            expression = try NSRegularExpression(pattern: rule.wholeWord ? whole(literal(rule.find)) : literal(rule.find),
                                                 options: caseless)
        case .words:
            expression = nil
        case .article:
            expression = try NSRegularExpression(
                pattern: "(?<![\\p{L}\\p{N}'’\\-.])(?:[Aa]n?|AN)\\s+(?:\(expanded(rule.find)))(?![\\p{L}'’]*[_(])", options: [])
        case .regex:
            var options = caseless
            if rule.dotMatchesNewlines { options.insert(.dotMatchesLineSeparators) }
            if rule.anchorsMatchLines { options.insert(.anchorsMatchLines) }
            expression = try NSRegularExpression(pattern: expanded(rule.find), options: options)
        }
        words = Dictionary(rule.words.map { (Self.key($0.key, caseSensitive: rule.caseSensitive), $0.value) },
                           uniquingKeysWith: { first, _ in first })
        phrases = Dictionary(grouping: words.keys.filter { $0.contains(" ") }
            .sorted { ($0.count, $0) > ($1.count, $1) }.map { $0.split(separator: " ").map(String.init) }) { $0[0].lowercased() }
        firstWord = (rule.type == .phrase || rule.type == .term) && rule.wholeWord && rule.find.first?.isLetter == true
            ? String(rule.find.prefix { $0.isLetter }).lowercased() : nil
        before = try rule.before.map { try NSRegularExpression(pattern: expanded($0), options: [.caseInsensitive]) }
        after = try rule.after.map { try NSRegularExpression(pattern: expanded($0), options: [.caseInsensitive]) }
    }

    private static func key(_ s: String, caseSensitive: Bool) -> String {
        let folded = s.replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return caseSensitive ? folded : folded.lowercased()
    }

    func matches(in text: String, words split: SkillWords) -> [SkillMatch] {
        if let firstWord, !split.present.contains(firstWord) { return [] }
        if !rule.needs.isEmpty, !rule.needs.contains(where: split.present.contains) { return [] }
        let ns = text as NSString
        guard let expression else {
            return entries(in: split, of: ns).compactMap { match(at: $0.range, entry: ($0.key, $0.value), nil, in: text, ns) }
        }
        return expression.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { match(at: $0.range, entry: nil, $0, in: text, ns) }
    }

    private func match(at range: NSRange, entry: (key: String, value: String)?, _ m: NSTextCheckingResult?,
                       in text: String, _ ns: NSString) -> SkillMatch? {
        func expand(_ template: String) -> String {
            guard let m, let expression else { return template }
            return expression.replacementString(for: m, in: text, offset: 0, template: template)
        }
        if let before {
            let start = max(0, range.location - 160)
            let context = ns.substring(with: NSRange(location: start, length: range.location - start))
            guard before.firstMatch(in: context, range: NSRange(location: 0, length: (context as NSString).length)) != nil
            else { return nil }
        }
        if let after {
            let start = NSMaxRange(range)
            let length = min(160, ns.length - start)
            let context = ns.substring(with: NSRange(location: start, length: length))
            guard after.firstMatch(in: context, range: NSRange(location: 0, length: (context as NSString).length)) != nil
            else { return nil }
        }
        if rule.type != .regex, Self.isQuoted(range, in: ns) { return nil }
        let original = ns.substring(with: range)
        if rule.type == .article { return Self.fittedArticle(original, at: range) }
        var replacement: String
        switch rule.type {
        case .phrase, .term:
            replacement = rule.preserveCase ? PhraseRule.cased(rule.replace, like: original) : rule.replace
        case .words:
            let right = entry?.value ?? original
            replacement = rule.preserveCase ? PhraseRule.cased(right, like: original) : right
        case .regex, .article:
            replacement = expand(rule.replace)
        }
        if rule.type == .regex, rule.preserveCase {
            replacement = PhraseRule.cased(replacement, like: original)
        }
        var alternatives: [String] = []
        for value in rule.alternatives {
            let raw = rule.type == .regex ? expand(value) : value
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != replacement, trimmed != original else { continue }
            let cased = rule.preserveCase ? PhraseRule.cased(trimmed, like: original) : trimmed
            if cased != replacement, !alternatives.contains(cased), alternatives.count < 2 { alternatives.append(cased) }
        }
        guard rule.type != .regex else {
            return SkillMatch(range: range, original: original, replacement: replacement, alternatives: alternatives)
        }
        replacement = Self.apostrophes(replacement, like: original, in: text)
        alternatives = alternatives.map { Self.apostrophes($0, like: original, in: text) }
        return Self.withArticle(SkillMatch(range: range, original: original, replacement: replacement,
                                           alternatives: alternatives,
                                           wordID: rule.isPlainWordList ? entry.map { SkillRule.wordID($0.key) } : nil),
                                in: ns)
    }

    /// The entries of a `words` rule in the text: whole words, the word before an “'s”, and phrases. A short word in
    /// capitals is an abbreviation (HES), unless the whole text is in capitals.
    private func entries(in split: SkillWords, of text: NSString) -> [(range: NSRange, key: String, value: String)] {
        var found: [(range: NSRange, key: String, value: String)] = []
        var next = 0
        func key(_ w: SkillWords.Word) -> String {
            rule.caseSensitive ? w.text : w.key
        }
        for (i, word) in split.all.enumerated() where i >= next && word.standsAlone {
            if !phrases.isEmpty, let phrase = phrases[word.key]?.first(where: { p in
                i + p.count <= split.all.count && p.indices.allSatisfy { k in
                    let w = split.all[i + k]
                    guard key(w) == p[k], w.standsAlone else { return false }
                    guard k > 0 else { return true }
                    let from = NSMaxRange(split.all[i + k - 1].range)
                    return text.substring(with: NSRange(location: from, length: w.range.location - from)).allSatisfy(\.isWhitespace)
                }
            }), let value = words[phrase.joined(separator: " ")] {
                let end = NSMaxRange(split.all[i + phrase.count - 1].range)
                found.append((NSRange(location: word.range.location, length: end - word.range.location),
                              phrase.joined(separator: " "), value))
                next = i + phrase.count
                continue
            }
            var k = key(word), length = word.range.length
            if words[k] == nil {
                guard let mark = k.lastIndex(of: "'") else { continue }
                k = String(k[..<mark])
                length = k.utf16.count
            }
            guard let value = words[k] else { continue }
            let written = word.text.utf16.prefix(length)
            if (2...5).contains(length), written.allSatisfy({ (65...90).contains($0) }), hasLowercase(text) { continue }
            found.append((NSRange(location: word.range.location, length: length), k, value))
        }
        return found
    }

    private func hasLowercase(_ text: NSString) -> Bool {
        text.rangeOfCharacter(from: .lowercaseLetters).location != NSNotFound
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
                          alternatives: m.alternatives.map(fitted), wordID: m.wordID)
    }

    /// “a apple” → “an apple”, “an user” → “a user”; nil when the article fits, or the sound isn't certain.
    private static func fittedArticle(_ original: String, at range: NSRange) -> SkillMatch? {
        let article = original.prefix { $0.isLetter }, rest = original.dropFirst(article.count)
        guard let vowel = certainVowelSound(String(rest)), vowel != (article.count == 2) else { return nil }
        let first = String(article.prefix(1))
        return SkillMatch(range: range, original: original,
                          replacement: first + (vowel ? (rest.contains(where: \.isLowercase) ? "n" : first == "a" ? "n" : "N") : "") + rest)
    }

    /// `startsWithVowelSound`, or nil where speakers differ (an historic / a historic, a herb) or the spelling doesn't
    /// tell: a word in capitals may be read or spelled out (a NATO, an FAQ), so may one without a vowel (an ssh key). Nor does a letter of another alphabet.
    static func certainVowelSound(_ s: String) -> Bool? {
        let start = s.drop { !$0.isLetter && !$0.isNumber }
        guard let first = start.first, first.isASCII else { return nil }
        if first.isNumber {
            let digits = start.prefix { $0.isNumber }
            return digits.count > 2 && (digits.hasPrefix("11") || digits.hasPrefix("18")) ? nil : startsWithVowelSound(s)
        }
        let word = String(start.prefix { $0.isLetter }), l = word.lowercased()
        // X-ray, U-turn. Any other single letter is a name or a variable.
        if word.count == 1 { return first.isUppercase && start.dropFirst().first == "-" ? startsWithVowelSound(s) : nil }
        if isSpelledOut(word) { return startsWithVowelSound(s) }
        let shape = word.drop { $0.isUppercase }
        // Capitals inside the word: MiB, mRNA, iPhone, FAQs.
        if word.count - shape.count > 1 || shape.contains(where: \.isUppercase) { return nil }
        guard !spelledOut.contains(word.uppercased()), l != "faq", l != "sql",
              uncertainSoundRE.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) == nil else { return nil }
        return startsWithVowelSound(s)
    }

    /// No vowel, x or y before a consonant, or an h some leave silent.
    private static let uncertainSoundRE = try! NSRegularExpression(
        pattern: "^(?:[^aeiouy]+$|[xy][^aeiou]|x|h(?:erb|istor|otel|ero|abitu|ereditary|allucin|orrific|ysteric|undred|alf|um))")
}
