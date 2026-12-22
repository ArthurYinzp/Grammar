import Foundation

/// How strongly a suggestion asks to change the text. Correctness issues are errors; clarity, tone and wording
/// changes are suggestions; explicit house-style choices are preferences.
public enum FixSeverity: String, CaseIterable, Sendable, Codable {
    case error, suggestion, preference

    /// Higher wins when two findings cover the same span and their check priorities tie.
    public var rank: Int {
        switch self {
        case .error: 3
        case .suggestion: 2
        case .preference: 1
        }
    }

    /// The conservative default for a check category. A detector may override it per finding.
    public static func defaultSeverity(for category: FixCategory) -> FixSeverity {
        switch category {
        case .spelling, .grammar, .punctuation, .citation, .translation:
            .error
        case .style, .inclusive:
            .preference
        case .clarity, .rewrite, .academic, .tone, .fluency, .readability, .aiStyle:
            .suggestion
        }
    }
}

public extension FixCategory {
    /// Only mechanical correctness is safe for bulk auto-application. Subjective or meaning-sensitive categories
    /// remain individually confirmable unless a deterministic producer explicitly says otherwise.
    var defaultCanAutoApply: Bool {
        switch self {
        case .spelling, .grammar, .punctuation, .citation, .translation:
            true
        case .clarity, .rewrite, .academic, .tone, .fluency, .inclusive, .readability, .style, .aiStyle:
            false
        }
    }

    /// A conservative prior for a model-generated suggestion. Deterministic rules use 1 instead.
    var defaultLLMConfidence: Double {
        switch self {
        case .translation, .grammar, .punctuation, .spelling: 0.82
        case .clarity, .academic, .fluency, .tone, .readability: 0.72
        case .rewrite, .inclusive, .style, .citation, .aiStyle: 0.68
        }
    }
}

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

    public init(variant: EnglishVariant = .us, audience: String = "", targetTone: String? = nil,
                citationStyle: String? = nil, styleRules: [String] = [], personalDictionary: [String] = [],
                domain: WritingDomain? = nil) {
        self.variant = variant
        self.audience = audience
        self.targetTone = targetTone
        self.citationStyle = citationStyle
        self.styleRules = styleRules
        self.personalDictionary = personalDictionary
        self.domain = domain
    }

    /// Bounded context block appended before `<text>` in the user message. Limits keep a long style guide from
    /// crowding out the paragraph itself.
    public var promptBlock: String {
        var lines: [String] = []
        lines.append("Language variant: \(variant == .uk ? "British English" : "American English")")
        if let domain, domain != .general { lines.append("Writing domain: \(domain.rawValue)") }
        let a = audience.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty { lines.append("Audience: \(String(a.prefix(200)))") }
        if let targetTone, !targetTone.isEmpty { lines.append("Target tone: \(targetTone)") }
        if let citationStyle, !citationStyle.isEmpty { lines.append("Citation style: \(citationStyle)") }
        let rules = styleRules.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(30)
        if !rules.isEmpty { lines.append("User style rules:\n" + rules.map { "- " + String($0.prefix(160)) }.joined(separator: "\n")) }
        let words = personalDictionary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(100)
        if !words.isEmpty { lines.append("Never rewrite these personal-dictionary words: " + words.joined(separator: ", ")) }
        return lines.isEmpty ? "" : "<writing_context>\n" + lines.joined(separator: "\n") + "\n</writing_context>\n"
    }
}

/// Why a proposed edit was rejected by the deterministic guard. These are diagnostics; the UI still only gets
/// suggestions that passed.
public enum SuggestionIssue: String, Equatable, Sendable {
    case invalidRange
    case emptyOrUnchanged
    case tooLong
    case protectedToken
    case translationShape
    case addsChinese
    case spellingVariantOnly
    case numberChanged
    case citationChanged
    case personalWordChanged
    case properNameChanged
}

public struct SuggestionValidation: Equatable, Sendable {
    public var edit: Edit?
    public var issue: SuggestionIssue?

    public var isValid: Bool { edit != nil && issue == nil }

    public static func accepted(_ edit: Edit) -> SuggestionValidation {
        SuggestionValidation(edit: edit, issue: nil)
    }

    public static func rejected(_ issue: SuggestionIssue) -> SuggestionValidation {
        SuggestionValidation(edit: nil, issue: issue)
    }
}

/// Deterministic checks shared by every LLM-backed path. The model proposes; this guard decides whether the edit
/// is structurally safe enough to become a `Finding`. It never tries to judge style or fluency.
public enum SuggestionValidator {
    public static let maxOriginalUTF16 = 800
    public static let maxGrowthUTF16 = 80
    public static let maxGrowthFactor = 3
    /// Chinese-to-English translations expand ~4–6x in UTF-16 length (one Han scalar → one English word).
    public static let maxTranslationOriginalUTF16 = 2000
    public static let maxTranslationGrowthUTF16 = 160
    public static let maxTranslationGrowthFactor = 8

    private static let numberRE = try! NSRegularExpression(pattern: #"\d+(?:[.,:/-]\d+)*%?"#)
    private static let chineseExemptNumberRE = try! NSRegularExpression(
        pattern: #"第\d+|\d{1,2}(?:月|点半?|时(?:\d{1,2}分)?)"#
    )
    private static let bracketedCitationRE = try! NSRegularExpression(pattern: #"\[\d+(?:\s*[-,;]\s*\d+)*\]"#)
    private static let authorYearCitationRE = try! NSRegularExpression(
        pattern: #"\([A-Z][^()\n]{0,80}?(?:19|20)\d{2}[a-z]?(?:,\s*p{1,2}\.\s*\d+)?\)"#)
    private static let capitalizedTokenRE = try! NSRegularExpression(
        pattern: #"(?<![\p{Script=Latin}])\p{Lu}[\p{Script=Latin}\p{M}'’-]*(?![\p{Script=Latin}])"#
    )
    private static let wordRE = try! NSRegularExpression(pattern: #"[\p{L}\p{N}'’-]+"#)
    private static let commonSentenceStarts: Set<String> = [
        "a", "about", "across", "after", "all", "although", "among", "an", "and", "around", "as",
        "at", "because", "before", "between", "but", "by", "despite", "during", "finally", "first",
        "for", "from", "furthermore", "he", "her", "here", "his", "however", "i", "if", "in", "into",
        "it", "its", "many", "moreover", "most", "no", "not", "of", "on", "onto", "or", "our",
        "over", "second", "she", "since", "so", "some", "that", "the", "their", "there", "these",
        "they", "third", "this", "those", "through", "to", "ultimately", "under", "unless", "until",
        "upon", "we", "when", "whether", "while", "with", "within", "without", "yet", "you", "your",
        "additionally", "therefore",
    ]
    private static let nameTitles: Set<String> = ["dr", "mr", "mrs", "ms", "prof", "professor", "sir", "madam"]

    /// Validates one candidate edit against the actual text. `protected` contains absolute UTF-16 ranges in `text`.
    /// On success the returned edit may have a respelling restored to the writer's original spelling.
    public static func validate(_ edit: Edit, category: FixCategory, in text: String,
                                protected: [NSRange] = [], protectedWords: [String] = []) -> SuggestionValidation {
        let ns = text as NSString
        guard edit.range.location >= 0, NSMaxRange(edit.range) <= ns.length,
              ns.substring(with: edit.range) == edit.original else { return .rejected(.invalidRange) }
        guard !edit.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              edit.original != edit.replacement else { return .rejected(.emptyOrUnchanged) }
        let maxOrig = category == .translation ? maxTranslationOriginalUTF16 : maxOriginalUTF16
        let growthFactor = category == .translation ? maxTranslationGrowthFactor : maxGrowthFactor
        let growthPad = category == .translation ? maxTranslationGrowthUTF16 : maxGrowthUTF16
        guard edit.original.utf16.count <= maxOrig,
              edit.replacement.utf16.count <= edit.original.utf16.count * growthFactor + growthPad else {
            return .rejected(.tooLong)
        }

        var working = edit
        if category == .translation {
            guard AdvancedCheck.containsChinese(working.original), !AdvancedCheck.containsChinese(working.replacement) else {
                return .rejected(.translationShape)
            }
            let others = protected.filter { !AdvancedCheck.containsChinese(ns.substring(with: $0)) }
            // A whole-sentence translation may include embedded English tokens (iPhone, GitHub, a URL or code).
            // It may cover one only when the whole token stays inside the edit and survives verbatim.
            for tokenRange in others where ProtectedTokens.touches(working.range, [tokenRange]) {
                let token = ns.substring(with: tokenRange)
                let contained = tokenRange.location >= working.range.location
                    && NSMaxRange(tokenRange) <= NSMaxRange(working.range)
                guard contained, working.replacement.contains(token) else { return .rejected(.protectedToken) }
            }
        } else {
            guard !AdvancedCheck.containsChinese(working.replacement) else { return .rejected(.addsChinese) }
            if ProtectedTokens.touches(working.range, protected) {
                // Models sometimes include a nearby URL, mention or identifier as unchanged outer context so
                // the quote is unique in the paragraph. Trim unchanged outer tokens before rejecting so a real
                // fix next to a protected token survives with a tight range.
                if let trimmed = trimUnchangedOuterTokens(working, in: ns),
                   !ProtectedTokens.touches(trimmed.range, protected) {
                    working = trimmed
                } else {
                    return .rejected(.protectedToken)
                }
            }
        }

        // The model sometimes switches colour/color, organise/organize, etc. Restore the spelling variant; if that
        // was the only change, the candidate is no longer a fix.
        guard let restored = SpellingVariant.restore(working) else { return .rejected(.spellingVariantOnly) }
        var clean = restored
        if clean.replacement == clean.original { return .rejected(.emptyOrUnchanged) }

        let spanStartsSentence = isSentenceStart(at: clean.range.location, in: ns)
        let factIssue = preservesFacts(original: clean.original, replacement: clean.replacement,
                                       category: category, protectedWords: protectedWords,
                                       firstTokenIsSentenceStart: spanStartsSentence)
        if let factIssue { return .rejected(factIssue) }

        // Returning the original string rather than trusting a stale copy also keeps ranges and text in sync.
        clean.original = ns.substring(with: clean.range)
        return .accepted(clean)
    }

    /// Lightweight re-check for edits that already passed `validate(...)` during locate: verifies the range still
    /// matches `text`, enforces current `protected` ranges and `protectedWords` (e.g. after cache hit or setting
    /// change), without re-running full number/citation/proper-name regex scans.
    public static func revalidateProtected(_ edit: Edit, category: FixCategory, in text: String,
                                           protected: [NSRange] = [], protectedWords: [String] = []) -> Edit? {
        let ns = text as NSString
        guard edit.range.location >= 0, NSMaxRange(edit.range) <= ns.length,
              ns.substring(with: edit.range) == edit.original,
              edit.original != edit.replacement else { return nil }
        var working = edit
        if category == .translation {
            let others = protected.filter { !AdvancedCheck.containsChinese(ns.substring(with: $0)) }
            for tokenRange in others where ProtectedTokens.touches(working.range, [tokenRange]) {
                let token = ns.substring(with: tokenRange)
                let contained = tokenRange.location >= working.range.location
                    && NSMaxRange(tokenRange) <= NSMaxRange(working.range)
                guard contained, working.replacement.contains(token) else { return nil }
            }
        } else if ProtectedTokens.touches(working.range, protected) {
            if let trimmed = trimUnchangedOuterTokens(working, in: ns),
               !ProtectedTokens.touches(trimmed.range, protected) {
                working = trimmed
            } else {
                return nil
            }
        }
        if !protectedWords.isEmpty {
            let origLower = working.original.lowercased()
            let replLower = working.replacement.lowercased()
            for word in protectedWords.map({ $0.lowercased() }).filter({ !$0.isEmpty })
            where containsWord(word, in: origLower) && !containsWord(word, in: replLower) {
                return nil
            }
        }
        working.original = ns.substring(with: working.range)
        return working
    }

    /// Trims identical leading and trailing whitespace-delimited tokens from `edit` while keeping a non-empty
    /// changed span. Used when an LLM includes an unchanged protected token (e.g. a URL or identifier) at the
    /// edge of its quote for uniqueness.
    private static func trimUnchangedOuterTokens(_ edit: Edit, in ns: NSString) -> Edit? {
        func splitRuns(_ s: String) -> [String] {
            var runs: [String] = []
            var current = ""
            var inSpace: Bool?
            for ch in s {
                let ws = ch.isWhitespace
                if let prev = inSpace, prev != ws {
                    runs.append(current)
                    current = String(ch)
                    inSpace = ws
                } else {
                    current.append(ch)
                    inSpace = ws
                }
            }
            if !current.isEmpty { runs.append(current) }
            return runs
        }
        let orig = splitRuns(edit.original)
        let repl = splitRuns(edit.replacement)
        guard !orig.isEmpty, !repl.isEmpty else { return nil }

        var oStart = 0, rStart = 0
        var oEnd = orig.count, rEnd = repl.count
        var leadUTF16 = 0
        while oStart < oEnd, rStart < rEnd, orig[oStart] == repl[rStart] {
            // Stop if trimming this run would leave `original` with no non-whitespace content.
            let remainingHasWord = orig[(oStart + 1)..<oEnd].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !remainingHasWord { break }
            leadUTF16 += orig[oStart].utf16.count
            oStart += 1
            rStart += 1
        }
        var trailUTF16 = 0
        while oEnd > oStart, rEnd > rStart, orig[oEnd - 1] == repl[rEnd - 1] {
            let remainingHasWord = orig[oStart..<(oEnd - 1)].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !remainingHasWord { break }
            trailUTF16 += orig[oEnd - 1].utf16.count
            oEnd -= 1
            rEnd -= 1
        }
        guard leadUTF16 > 0 || trailUTF16 > 0 else { return nil }
        let newRange = NSRange(location: edit.range.location + leadUTF16,
                               length: edit.range.length - leadUTF16 - trailUTF16)
        guard newRange.length > 0, NSMaxRange(newRange) <= ns.length else { return nil }
        let newOrig = orig[oStart..<oEnd].joined()
        let newRepl = repl[rStart..<rEnd].joined()
        guard newOrig != newRepl, ns.substring(with: newRange) == newOrig else { return nil }
        return Edit(range: newRange, original: newOrig, replacement: newRepl)
    }

    /// True when a whole-paragraph or whole-sentence rewrite preserves numbers, citations, proper names and the
    /// user's personal vocabulary. Used by paraphrase and paragraph rewrite, where there is no small edit span.
    public static func preservesFacts(original: String, replacement: String,
                                      protectedWords: [String] = []) -> Bool {
        preservesFacts(original: original, replacement: replacement, category: .rewrite,
                       protectedWords: protectedWords, firstTokenIsSentenceStart: true) == nil
    }

    private static func preservesFacts(original: String, replacement: String, category: FixCategory,
                                       protectedWords: [String],
                                       firstTokenIsSentenceStart: Bool) -> SuggestionIssue? {
        if category == .translation {
            if !preservesTranslationNumbers(original: original, replacement: replacement) {
                return .numberChanged
            }
        } else if numbers(in: original) != numbers(in: replacement) {
            return .numberChanged
        }
        // Citation-style edits deliberately change comma/ampersand/year formatting, but the year itself is still
        // covered by `numbers(in:)`.
        if category != .citation, citations(in: original) != citations(in: replacement) {
            return .citationChanged
        }
        let originalNames = protectedProperNames(in: original, firstTokenIsSentenceStart: firstTokenIsSentenceStart)
        let replacementNames = protectedProperNames(in: replacement, firstTokenIsSentenceStart: firstTokenIsSentenceStart)
        if category == .translation {
            // Mixed Chinese sentences sometimes capitalize a common English noun ("今天Meeting讨论了") that becomes
            // lowercase in English ("Today's meeting..."). Keep all-caps acronyms strict (stripping possessive 's)
            // and match mixed-case tokens case-insensitively against words in the translation.
            func baseToken(_ s: String) -> String {
                for suffix in ["'s", "’s"] where s.hasSuffix(suffix) {
                    return String(s.dropLast(suffix.count))
                }
                return s
            }
            let replacementLower = replacement.lowercased()
            let replacementExact = Set(replacementNames.flatMap { [$0, baseToken($0)] })
            for name in originalNames {
                let stem = baseToken(name)
                let letters = stem.filter(\.isLetter)
                let isAcronym = letters.count >= 2 && letters == letters.uppercased()
                if isAcronym {
                    if !replacementExact.contains(stem) { return .properNameChanged }
                } else if !containsWord(stem.lowercased(), in: replacementLower) {
                    return .properNameChanged
                }
            }
        } else {
            let replacementSet = Set(replacementNames)
            if !originalNames.allSatisfy(replacementSet.contains) { return .properNameChanged }
        }
        if !protectedWords.isEmpty {
            let lower = replacement.lowercased()
            for word in protectedWords.map({ $0.lowercased() }).filter({ !$0.isEmpty })
            where containsWord(word, in: original.lowercased()) && !containsWord(word, in: lower) {
                return .personalWordChanged
            }
        }
        return nil
    }

    /// For Chinese-to-English translations, months ("3月" → "March"), clock hours ("3点" → "3:00 PM"), ordinals
    /// ("第1" → "first") and small standalone counts (1–12, e.g. "2次" → "twice") legitimately convert into words
    /// or `HH:MM` notation. Years, decimals, percentages and larger quantities must still survive verbatim.
    private static func preservesTranslationNumbers(original: String, replacement: String) -> Bool {
        let origNS = original as NSString
        let allOrig = NSRange(location: 0, length: origNS.length)
        let exemptRanges = chineseExemptNumberRE.matches(in: original, range: allOrig).map(\.range)
        let replNumbers = Set(numbers(in: replacement))
        for m in numberRE.matches(in: original, range: allOrig) {
            let r = m.range
            if exemptRanges.contains(where: { NSIntersectionRange($0, r).length > 0 }) { continue }
            let token = origNS.substring(with: r).replacingOccurrences(of: " ", with: "")
            // Plain small integers 1…12 without decimal/percent/separator often translate as words ("two", "twice").
            if let n = Int(token), (1...12).contains(n),
               !token.contains("%"), !token.contains("."), !token.contains(","), !token.contains(":") {
                continue
            }
            if !replNumbers.contains(token) && !replacement.contains(token) {
                return false
            }
        }
        return true
    }

    private static func numbers(in text: String) -> [String] {
        matches(numberRE, in: text).map { $0.replacingOccurrences(of: " ", with: "") }.sorted()
    }

    private static func citations(in text: String) -> [String] {
        (matches(bracketedCitationRE, in: text) + matches(authorYearCitationRE, in: text))
            .map { normalizeCitation($0) }.sorted()
    }

    private static func normalizeCitation(_ citation: String) -> String {
        citation.replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .lowercased()
    }

    /// Names that an LLM rewrite should never silently replace: all-capital acronyms anywhere, and capitalized
    /// non-function words, including uncommon sentence-initial words. This is deliberately conservative: a rewrite
    /// may be rejected rather than silently changing a person or organization name.
    private static func protectedProperNames(in text: String, firstTokenIsSentenceStart: Bool) -> [String] {
        let ns = text as NSString
        let matches = capitalizedTokenRE.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [String] = []
        for (index, m) in matches.enumerated() {
            let token = ns.substring(with: m.range)
            if token == "I" { continue }
            let letters = token.filter(\.isLetter)
            let acronym = letters.count >= 2 && letters == letters.uppercased()
            let initial = index == 0 ? firstTokenIsSentenceStart : isSentenceInitial(m.range, in: ns)
            if !acronym, initial {
                let lower = token.lowercased()
                if commonSentenceStarts.contains(lower) { continue }
                let titled = nameTitles.contains(lower)
                var followedByCapitalizedWord = false
                if index + 1 < matches.count {
                    let next = matches[index + 1]
                    let gap = NSRange(location: NSMaxRange(m.range), length: next.range.location - NSMaxRange(m.range))
                    followedByCapitalizedWord = gap.length > 0 && gap.length <= 3
                        && ns.substring(with: gap).trimmingCharacters(in: .whitespaces).isEmpty
                }
                if !titled, !followedByCapitalizedWord { continue }
            }
            out.append(token)
        }
        return out
    }

    private static func isSentenceStart(at location: Int, in ns: NSString) -> Bool {
        isSentenceInitial(NSRange(location: location, length: 0), in: ns)
    }

    private static func isSentenceInitial(_ range: NSRange, in ns: NSString) -> Bool {
        var i = range.location - 1
        while i >= 0 {
            let ch = ns.character(at: i)
            if let scalar = Unicode.Scalar(ch), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                i -= 1
                continue
            }
            return ".!?:\n".unicodeScalars.contains { $0.value == ch }
        }
        return true
    }

    private static func matches(_ re: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    private static func containsWord(_ word: String, in text: String) -> Bool {
        let ns = text as NSString
        return wordRE.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .contains { ns.substring(with: $0.range) == word }
    }
}
