import Foundation
import GrammarCore

/// Local, deterministic signs that a text reads machine-written. No network. The taxonomy follows the open-source
/// "humanizer" skill (its patterns: staging, rhythm, inflation and borrowed authority, chat leftovers), Wikipedia's
/// "Signs of AI writing", and modern 2025/2026 LLM fingerprints (antithesis framing, triadic lists, rhetorical Q&A
/// setups, false ranges, uniform paragraph pacing).
///
/// A single match proves nothing: density and cross-family co-occurrence matter, so signals are weighted by kind,
/// counted per 100 words, and capped per kind. Code blocks and URLs are masked before scanning so technical syntax
/// never pollutes stylometric ratios.
///
/// What is never a signal by itself: simple vocabulary, low word variety, short or uniform sentences, and grammar
/// mistakes. Non-native writers produce all of these, so type-token ratio is only reported, uniform sentence/paragraph
/// rhythm only adds to a score that other kinds of signal already started, and authentic concrete anchors (times,
/// measurements, citations, contractions, direct quotes) gently dampen false positives.
public enum AIStyleSignals {
    public enum Kind: String, CaseIterable, Sendable {
        /// Words chat models overuse ("delve", "tapestry", "pivotal", "streamline", "elevate").
        case lexical
        /// Sentence & layout shapes ("not just X but Y", -ing tails, rule-of-three triads, repeated openings, em dashes).
        case structural
        /// Stock moves (transitions, rhetorical setups, inflated significance, vague authority, stacked hedges, copula avoidance).
        case rhetorical
        /// Left over from a chat ("I hope this helps", knowledge-cutoff disclaimers, placeholders): strong alone.
        case residue

        public var title: String {
            switch self {
            case .lexical: String(localized: "AI vocabulary")
            case .structural: String(localized: "Rhythm & structure")
            case .rhetorical: String(localized: "Stock rhetoric")
            case .residue: String(localized: "Chat leftovers")
            }
        }
    }

    public struct Pattern: Sendable {
        public let id: String
        public let kind: Kind
        /// Points per hit per 100 words, before the kind's cap.
        public let weight: Double
        let regex: NSRegularExpression

        init(_ id: String, _ kind: Kind, _ weight: Double, _ pattern: String) {
            self.id = id
            self.kind = kind
            self.weight = weight
            regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }

    public struct Hit: Equatable, Sendable {
        public var pattern: String
        public var range: NSRange
    }

    /// Per-sentence AI-style risk tier derived from multi-family signal density, domain calibration,
    /// human-anchor dampening, and adjacent-sentence context clustering.
    public enum SentenceRiskLevel: String, CaseIterable, Comparable, Sendable {
        case low
        case medium
        case high

        private var rank: Int {
            switch self {
            case .low: 0
            case .medium: 1
            case .high: 2
            }
        }

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

        public static func from(score: Int) -> Self {
            switch score {
            case 65...: .high
            case 35..<65: .medium
            default: .low
            }
        }

        public var title: String {
            switch self {
            case .low: String(localized: "Low risk")
            case .medium: String(localized: "Medium risk")
            case .high: String(localized: "High risk")
            }
        }

        public var highlightKind: String {
            switch self {
            case .high: "ai-high"
            case .medium: "ai-medium"
            case .low: "ai-low"
            }
        }
    }

    public struct SentenceAssessment: Equatable, Sendable {
        public var range: NSRange
        /// 0…100 calibrated local AI-style risk for this sentence.
        public var score: Int
        public var level: SentenceRiskLevel
        /// Deduplicated pattern IDs matched inside this sentence, in occurrence order.
        public var patternIDs: [String]
        /// Independent signal families triggered in this sentence.
        public var families: Set<Kind>
        /// Concrete human-authorship anchors (metrics, times, citations, contractions, quotes) inside this sentence.
        public var humanAnchors: Int
        /// Context boost added when immediately adjacent sentences are high-risk.
        public var clusterBoost: Int

        public init(range: NSRange, score: Int, level: SentenceRiskLevel, patternIDs: [String],
                    families: Set<Kind>, humanAnchors: Int = 0, clusterBoost: Int = 0) {
            self.range = range
            self.score = score
            self.level = level
            self.patternIDs = patternIDs
            self.families = families
            self.humanAnchors = humanAnchors
            self.clusterBoost = clusterBoost
        }
    }

    public struct Report: Equatable, Sendable {
        public var words = 0
        public var sentences: [NSRange] = []
        public var meanSentenceLength = 0.0
        /// Coefficient of variation of sentence length: low means uniform ("low burstiness").
        public var burstiness = 0.0
        /// Coefficient of variation of paragraph word counts (nil when fewer than 3 substantial paragraphs).
        public var paragraphUniformity: Double?
        public var typeTokenRatio = 0.0
        /// Concrete human-authorship anchors (specific numbers/times/metrics, citations, contractions, direct quotes).
        public var humanGroundings = 0
        public var hits: [Hit] = []
        /// What the fitted model reads; nil without running prose (a list, a CV, one word).
        public var measured: AIStyleFeatures.Measured?
        /// What raised the fitted model's score, in words; empty below “some”.
        public var reasons: [String] = []
        /// 0…100, the calibrated local estimate.
        public var score = 0
        /// Kinds of signal with at least one hit.
        public var kinds: Set<Kind> = []
        /// Capped contribution per signal family (0…cap).
        public var kindScores: [Kind: Int] = [:]
        /// Per-sentence risk breakdown in document order.
        public var sentenceAssessments: [SentenceAssessment] = []

        public func count(_ pattern: String) -> Int { hits.filter { $0.pattern == pattern }.count }

        /// Sentences assessed as High risk (score ≥ 65).
        public var highRiskSentences: [SentenceAssessment] {
            sentenceAssessments.filter { $0.level == .high }
        }

        /// Sentences assessed as Medium risk (score 35…64).
        public var mediumRiskSentences: [SentenceAssessment] {
            sentenceAssessments.filter { $0.level == .medium }
        }

        /// All sentences assessed as Medium or High risk.
        public var riskySentences: [SentenceAssessment] {
            sentenceAssessments.filter { $0.level >= .medium }
        }

        /// Best-overlapping sentence assessment for a given UTF-16 range, if any.
        public func assessment(for range: NSRange) -> SentenceAssessment? {
            sentenceAssessments
                .filter { NSIntersectionRange($0.range, range).length > 0 }
                .max { NSIntersectionRange($0.range, range).length < NSIntersectionRange($1.range, range).length }
        }

        /// Ranges of the sentences to surface (Medium or High risk).
        public var flaggedSentences: [NSRange] { riskySentences.map(\.range) }

        /// Matched pattern IDs inside a sentence range, in occurrence order (deduplicated).
        public func patternIDs(in range: NSRange) -> [String] {
            var seen = Set<String>()
            var out: [String] = []
            for h in hits where NSIntersectionRange(h.range, range).length > 0 {
                if seen.insert(h.pattern).inserted { out.append(h.pattern) }
            }
            return out
        }

        /// One line per signal for the judge's prompt and the panel.
        public var summary: String {
            var parts = [String(format: "%d words, %d sentences, mean sentence length %.1f words, length variation %.2f, "
                                + "type-token ratio %.2f", words, sentences.count, meanSentenceLength, burstiness, typeTokenRatio)]
            if let pu = paragraphUniformity {
                parts.append(String(format: "paragraph length variation %.2f", pu))
            }
            if humanGroundings > 0 {
                parts.append("concrete human anchors ×\(humanGroundings)")
            }
            let counts = Dictionary(grouping: hits, by: \.pattern).mapValues(\.count)
            for (id, n) in counts.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }) {
                parts.append("\(id) ×\(n)")
            }
            let highCount = highRiskSentences.count
            let medCount = mediumRiskSentences.count
            if highCount > 0 || medCount > 0 {
                parts.append("\(highCount) high-risk, \(medCount) medium-risk sentence(s)")
            }
            parts.append("local score \(score)")
            return parts.joined(separator: "; ")
        }
    }

    static let w = "(?<![\\p{L}])"
    static let e = "(?![\\p{L}])"

    public static let patterns: [Pattern] = [
        Pattern("ai-vocabulary", .lexical, 1.0,
                "\(w)(additionally|crucial|delv(e|es|ed|ing)|tapestry|testament|underscor(e|es|ed|ing)|landscape|pivotal|"
                + "showcas(e|es|ed|ing)|foster(s|ed|ing)?|realm|intricate|intricacies|seamless(ly)?|robust|multifaceted|"
                + "vibrant|meticulous(ly)?|embark(s|ed|ing)?|holistic|paramount|nuanced|ever-evolving|game-changer|"
                + "leverag(e|es|ed|ing)|unlock(s|ed|ing)?|navigat(e|es|ing) the complexities|commendable|noteworthy|"
                + "elevat(e|es|ed|ing)|streamlin(e|es|ed|ing)|spearhead(s|ed|ing)?|bolster(s|ed|ing)?|catalyst|"
                + "paradigm|synergy|cornerstone|linchpin|redefin(e|es|ed|ing)|transformative|unparalleled|unprecedented|"
                + "myriad|plethora|endeavou?rs?|harness(es|ed|ing)?|cultivat(e|es|ed|ing)|embod(y|ies|ied|ying)|"
                + "resonat(e|es|ed|ing)|overarching|underpin(s|ned|ning)?|quintessential|burgeoning|actionable)\(e)"),
        Pattern("stock-transition", .rhetorical, 0.8,
                "(^|[.!?]\\s+|\\n)(moreover|furthermore|in conclusion|overall|ultimately|additionally|in summary|"
                + "to summarize|to summarise|to sum up|notably|importantly|crucially|essentially|fundamentally|"
                + "undoubtedly|in essence|in short|that being said|with that in mind|building on this|"
                + "moving forward|looking ahead|taken together|all in all)\(e)"),
        Pattern("not-just-but", .structural, 1.2,
                "\(w)(not (just|only|merely) [^.!?\\n]{1,60}?,? (but( also)?|rather)\(e)|"
                + "isn'?t (just|only|merely) [^.!?\\n]{1,50}?\\s*[;—–,]\\s*it'?s\(e)|"
                + "less [\\p{L}]+, more [\\p{L}]+|"
                + "it'?s not (about )?[^.!?\\n]{1,40}?\\s*[,;—–]\\s*it'?s (about )?|"
                + "more than just an? [\\p{L}]+|rather than simply [\\p{L}]+)"),
        Pattern("ing-tail", .structural, 1.0,
                ", (highlighting|underscoring|showcasing|emphasi[sz]ing|reflecting|symboli[sz]ing|cementing|"
                + "solidifying|contributing to|paving the way|ensuring|fostering|enabling|demonstrating|"
                + "illustrating|reinforcing|thereby [\\p{L}]+ing)\(e)"),
        Pattern("rhetorical-setup", .rhetorical, 0.9,
                "(^|[.!?]\\s+|\\n)(the (result|catch|reality|takeaway|bottom line|short answer|good news|bad news|truth)\\?|"
                + "why does this matter\\?|sound familiar\\?|what'?s more,|think about it:|consider this:)"),
        Pattern("false-range", .structural, 0.8,
                "\(w)(from (small|local|early|solo|emerging|humble|initial|everyday|simple|novice|entry-level|basic) "
                + "[\\p{L}\\s-]{2,24} to (global|large|enterprise|seasoned|modern|complex|advanced|cutting-edge|worldwide|massive) [\\p{L}\\s-]{2,24}|"
                + "ranging from [^.!?\\n]{3,35}? to [^.!?\\n]{3,35}?|"
                + "whether (you'?re|you are|it'?s|they'?re) [^.!?\\n]{2,35}? or [^.!?\\n]{2,35}?)"),
        Pattern("copula-avoidance", .rhetorical, 0.8,
                "\(w)(serves as|stands as|stands out as|boasts|acts as a testament|serves to|represents an? [\\p{L}]+|constitutes an? [\\p{L}]+)\(e)"),
        Pattern("inflated-significance", .rhetorical, 1.0,
                "\(w)(plays? an? (vital|crucial|pivotal|key|significant) role|a testament to|marks? an? (significant|pivotal) "
                + "(moment|milestone|shift)|rich (history|heritage|tapestry)|indelible mark|enduring legacy|"
                + "in today'?s (fast-paced|digital|ever-changing|modern) world|in an era of|in the realm of|"
                + "at the forefront of|cannot be overstated|more important than ever|bridges? the gap between|"
                + "strikes? a (delicate )?balance between|a double-edged sword|paves? the way for)\(e)"),
        Pattern("vague-authority", .rhetorical, 0.6,
                "\(w)(experts (say|agree|believe|note)|it is widely (believed|recognized|recognised|acknowledged)|"
                + "many (scholars|experts|people) (believe|argue)|research has shown|studies (show|suggest) that)\(e)"),
        Pattern("stacked-hedge", .rhetorical, 0.7,
                "\(w)(could potentially|may possibly|might potentially|could possibly|it could be argued that)\(e)"),
        Pattern("staging", .rhetorical, 0.8,
                "\(w)(let that sink in|here'?s the thing|at its core|what really matters|i'?m thrilled to (announce|share)|"
                + "the real (win|story) (is|here))\(e)"),
        Pattern("arguing-with-no-one", .rhetorical, 0.6,
                "\(w)(i'?m not saying|don'?t get me wrong|some might (say|argue))\(e)"),
        Pattern("sales-language", .lexical, 0.8,
                "\(w)(breathtaking|nestled in the heart of|groundbreaking|must-visit|stunning natural beauty|"
                + "seamlessly (blends|integrates))\(e)"),
        Pattern("challenges-formula", .rhetorical, 0.8,
                "\(w)(despite (its|these|this|their) [^.!?\\n]{1,60}?, [^.!?\\n]{0,40}?faces? (several |many |numerous )?challenges|"
                + "future (prospects|outlook) (remain|look) (bright|promising))\(e)"),
        Pattern("meta-commentary", .rhetorical, 0.9,
                "\(w)(it is worth noting( that)?|it'?s worth noting( that)?|it is important to note( that)?|"
                + "it'?s important to note( that)?|it should be noted( that)?|it bears noting( that)?|needless to say)\(e)"),
        Pattern("anaphoric-summary", .rhetorical, 0.9,
                "(^|[.!?]\\s+|\\n)(this (highlights|underscores|demonstrates|illustrates|reflects|reinforces|exemplifies)|"
                + "these (findings|factors|elements|developments) (highlight|underscore|demonstrate|illustrate|reflect))\(e)"),
        Pattern("vague-head-noun", .lexical, 0.7,
                "\(w)((key|core|crucial|essential|pivotal) (takeaways?|pillars?|drivers?|catalysts?))\(e)"),
        Pattern("placeholder", .residue, 3.0, "(\\[(your name|insert [^\\]]{1,30}|company name)\\]|20\\d\\d-xx-xx)"),
        // Polite phrases people write in every email: a weak hint, never proof.
        Pattern("assistant-courtesy", .rhetorical, 0.6,
                "\(w)(great question|i hope this helps|hope this clarifies|happy to help|certainly!|absolutely!|"
                + "of course!|let me know if you|feel free to (ask|reach out))(?![\\p{L}])"),
        Pattern("chatbot-residue", .residue, 4.0,
                "\(w)(as an ai( (language )?model| assistant)?,? (i|my)|here'?s (a|an) (revised|improved|polished) version|here('?s| is) a (quick )?breakdown|"
                + "let me break this down|want me to (go deeper|expand))\(e)"),
        Pattern("cutoff-disclaimer", .residue, 4.0,
                "\(w)(as of my (last )?(knowledge|training) (update|cutoff|cut-off)|i (don'?t|do not) have (real-time|access to "
                + "real-time)|up to my last (update|training))\(e)"),
    ]

    /// Marks that chat tools put into copied text and people don't type: citation tokens and the tag on links they open.
    static let traceID = "chat-trace"
    private static let traceRE = try! NSRegularExpression(
        pattern: #"contentReference\[[^\]\s]*\](?:\{index=\d+\})?|\boaicite\b|(?:cite)?turn\d+(?:search|view|news|fetch|image|file)\d+|【\d+(?::\d+)?†[^】\n]{0,60}】|\[cite_start\]|\[cite: ?\d+(?:, ?\d+)*\]|\butm_source=(?:chatgpt\.com|openai|copilot\.com)\b"#)

    /// Whether the match stands in quotation marks on its line: named or quoted, not left behind.
    private static func isQuoted(_ range: NSRange, in ns: NSString) -> Bool {
        let line = ns.lineRange(for: range)
        let before = ns.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let after = ns.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range)))
        if let open = before.lastIndex(of: "“"), !before[open...].contains("”"), after.contains("”") { return true }
        if before.filter({ $0 == "\"" }).count % 2 == 1, after.contains("\"") { return true }
        return "'‘".contains(before.last ?? " ") && "'’".contains(after.first ?? " ")
    }

    /// A reply pasted whole: it opens like a chat answer and closes with the stock line. Either alone is ordinary.
    private static let chatOpenerRE = try! NSRegularExpression(
        pattern: #"^\s*(great question|certainly|absolutely|of course)!"#, options: [.caseInsensitive])
    private static let chatCloserRE = try! NSRegularExpression(
        pattern: #"\b(i hope this helps|hope this clarifies)\b"#, options: [.caseInsensitive])

    /// Regexes for multi-occurrence structural patterns (only flagged when repeated).
    private static let triadRE = try! NSRegularExpression(
        pattern: #"\b[A-Za-z-]{4,},\s+[A-Za-z-]{4,},?\s+and\s+(?:more\s+)?[A-Za-z-]{4,}\b"#,
        options: [.caseInsensitive]
    )
    private static let boldLeadBulletRE = try! NSRegularExpression(
        pattern: #"(?m)^\s*(?:[-*•]|\d+\.)\s+\*\*[^*\n]{2,50}:?\*\*:?\s+"#
    )
    /// Concrete human-authorship anchors: contractions, exact times/metrics/currencies, in-text citations, direct quotes.
    private static let humanAnchorPatterns: [NSRegularExpression] = [
        #"\b(?:i'm|i've|i'd|i'll|don't|didn't|doesn't|can't|won't|wasn't|weren't|isn't|aren't|haven't|hasn't|couldn't|wouldn't|shouldn't|we're|we've|we'd|they're|they've)\b"#,
        #"\b\d{1,2}:\d{2}\b|[$£€¥]\d+(?:[.,]\d+)?|\b\d+(?:\.\d+)?%|\bp\s*[<≤=]\s*0?\.\d+\b"#,
        CitationPattern.authorYear + "|" + CitationPattern.numeric,
        #"“[^”\n]{4,80}”|"[^"\n]{4,80}""#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Standard academic discourse transitions discounted in `.academic` domain so scholarly writing isn't penalized.
    private static let academicStandardTransitions: Set<String> = [
        "moreover", "furthermore", "additionally", "notably", "importantly", "overall", "ultimately",
        "in conclusion", "in summary", "in short",
    ]

    static func pattern(_ id: String) -> Pattern? { patterns.first { $0.id == id } }

    /// Points a kind can add at most, so one overused word can't carry the score.
    static let caps: [Kind: Double] = [.lexical: 35, .structural: 30, .rhetorical: 30, .residue: 60]

    private static let maskRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: "```[\\s\\S]*?```"),
        try! NSRegularExpression(pattern: "`[^`\\n]+`"),
        try! NSRegularExpression(pattern: "(?i)\\b(?:https?://|ftp://|www\\.)[^\\s<>\"'`]+"),
    ]

    /// Replaces code blocks, inline code, and URLs with spaces of identical UTF-16 length so stylometry and
    /// pattern ranges stay accurate on technical/mixed documents.
    private static func proseMasked(_ text: String, links: Bool = true) -> String {
        let blocks = CodeDetector.blocks(in: text)
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var maskRanges = blocks
        for re in links ? maskRegexes : Array(maskRegexes.dropLast()) {
            maskRanges += re.matches(in: text, range: all).map(\.range)
        }
        guard !maskRanges.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for r in maskRanges {
            let safe = NSIntersectionRange(r, all)
            guard safe.length > 0 else { continue }
            mutable.replaceCharacters(in: safe, with: String(repeating: " ", count: safe.length))
        }
        return mutable as String
    }

    /// How many words `analyse` reads.
    static func proseWords(in text: String) -> Int { TextUnits.words(in: proseMasked(text)).count }

    public static func analyse(_ text: String, domain: WritingDomain = .general) -> Report {
        var r = Report()
        let prose = proseMasked(text)
        let ns = prose as NSString
        r.sentences = TextUnits.sentences(in: prose)
        let words = TextUnits.words(in: prose).map { ns.substring(with: $0).lowercased() }
        r.words = words.count
        guard r.words > 0 else { return r }
        r.typeTokenRatio = Double(Set(words).count) / Double(words.count)
        let lengths = r.sentences.map { Double(TextUnits.words(in: ns.substring(with: $0)).count) }.filter { $0 > 0 }
        if !lengths.isEmpty {
            let mean = lengths.reduce(0, +) / Double(lengths.count)
            let variance = lengths.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(lengths.count)
            r.meanSentenceLength = mean
            r.burstiness = mean > 0 ? variance.squareRoot() / mean : 0
        }
        // Paragraph-length uniformity: LLMs often output 3+ paragraphs with nearly identical word counts.
        let paraLengths = Paragraphs.ranges(in: prose)
            .map { Double(TextUnits.words(in: ns.substring(with: $0)).count) }
            .filter { $0 >= 25 }
        if paraLengths.count >= 3 {
            let mean = paraLengths.reduce(0, +) / Double(paraLengths.count)
            let variance = paraLengths.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(paraLengths.count)
            r.paragraphUniformity = mean > 0 ? variance.squareRoot() / mean : 0
        }
        let all = NSRange(location: 0, length: ns.length)
        // Concrete human-authorship anchors (used to gently dampen false alarms on grounded human writing).
        var anchorHits = 0
        for re in humanAnchorPatterns {
            anchorHits += re.numberOfMatches(in: prose, range: all)
        }
        r.humanGroundings = anchorHits

        for p in patterns {
            for m in p.regex.matches(in: prose, range: all) {
                // Sentence-start patterns match the punctuation before the word: keep only the word.
                var range = m.range
                let s = ns.substring(with: range)
                let lead = s.prefix { !$0.isLetter && $0 != "[" }.utf16.count
                range = NSRange(location: range.location + lead, length: range.length - lead)
                r.hits.append(Hit(pattern: p.id, range: range))
            }
        }
        // A trace is often part of a link, which the prose leaves out.
        let linked = proseMasked(text, links: false)
        r.hits += traceRE.matches(in: linked, range: all).map { Hit(pattern: traceID, range: $0.range) }
        r.hits.removeAll { weight(of: $0.pattern).kind == .residue && isQuoted($0.range, in: linked as NSString) }
        if let opener = chatOpenerRE.firstMatch(in: prose, range: all)?.range(at: 1),
           let closer = chatCloserRE.firstMatch(in: prose, range: all)?.range {
            r.hits.removeAll { $0.pattern == "assistant-courtesy"
                && (NSIntersectionRange($0.range, opener).length > 0 || NSIntersectionRange($0.range, closer).length > 0) }
            r.hits += [opener, closer].map { Hit(pattern: "chatbot-residue", range: $0) }
        }
        // Rule of three: parallel three-item triads, counted only when repeated (2+ times in the passage).
        let triads = triadRE.matches(in: prose, range: all).map(\.range)
        if triads.count >= 2 {
            r.hits += triads.map { Hit(pattern: "rule-of-three", range: $0) }
        }
        // Markdown bold-lead bullet templates ("- **Point:** ..."), counted only when 3+ bullets follow the template.
        let boldBullets = boldLeadBulletRE.matches(in: prose, range: all).map(\.range)
        if boldBullets.count >= 3 {
            r.hits += boldBullets.map { Hit(pattern: "bold-lead-list", range: $0) }
        }
        // Repeated sentence openings: the same first word for three sentences or more.
        var openings: [String: [NSRange]] = [:]
        for s in r.sentences {
            if let first = TextUnits.words(in: ns.substring(with: s)).first {
                let word = (ns.substring(with: s) as NSString).substring(with: first).lowercased()
                if !["the", "a", "i", "it", "this", "we", "in", "on", "to"].contains(word) {
                    openings[word, default: []].append(NSRange(location: s.location + first.location, length: first.length))
                }
            }
        }
        for (_, ranges) in openings where ranges.count >= 3 {
            r.hits += ranges.map { Hit(pattern: "repeated-opening", range: $0) }
        }
        // Em dashes: more than one per 60 words.
        let dashes = ns.components(separatedBy: "—").count - 1
        if dashes > 0, Double(dashes) / Double(r.words) > 1.0 / 60 {
            var from = 0
            while true {
                let d = ns.range(of: "—", range: NSRange(location: from, length: ns.length - from))
                if d.location == NSNotFound { break }
                r.hits.append(Hit(pattern: "em-dash", range: d))
                from = NSMaxRange(d)
            }
        }
        r.hits.sort { $0.range.location < $1.range.location }
        r.measured = AIStyleFeatures.measure(prose)
        r.kinds = Set(r.hits.map { weight(of: $0.pattern).kind })
        let (scored, perKind) = score(r, in: ns, domain: domain)
        // The patterns explain; the fitted model rates, being right far more often. Only chat leftovers speak for themselves.
        r.score = scored
        if let measured = r.measured, let model = AIStyleModel.bundled {
            let rated = model.score(measured, passages: AIStyleFeatures.passages(prose))
            r.score = r.kinds.contains(.residue) ? max(scored, rated) : rated
            if r.score >= AIRateScale.someFrom { r.reasons = model.reasons(measured) }
        }
        if let trace = r.hits.first(where: { $0.pattern == traceID }) {
            r.score = max(r.score, AIRateScale.strongFrom)
            r.reasons.insert(String(localized: "a chat tool's mark (“\((text as NSString).substring(with: trace.range))”)"), at: 0)
        }
        r.score = AIRateScale.capped(r.score, words: r.words, residue: r.kinds.contains(.residue))
        r.kindScores = perKind
        r.sentenceAssessments = assessSentences(r, prose: prose, in: ns, domain: domain)
        return r
    }

    static let extraWeights: [String: (Kind, Double)] = [
        "repeated-opening": (.structural, 0.6),
        "em-dash": (.structural, 0.5),
        "rule-of-three": (.structural, 0.7),
        "bold-lead-list": (.structural, 0.7),
        traceID: (.residue, 4.0),
    ]

    static func weight(of id: String) -> (kind: Kind, weight: Double) {
        pattern(id).map { ($0.kind, $0.weight) } ?? extraWeights[id] ?? (.structural, 0.5)
    }

    /// Human-readable short label for a pattern ID (for tooltips and the Originality panel).
    public static func displayName(for patternID: String) -> String {
        switch patternID {
        case "ai-vocabulary": String(localized: "AI buzzword")
        case "stock-transition": String(localized: "Stock transition")
        case "not-just-but": String(localized: "Antithesis framing")
        case "ing-tail": String(localized: "Participial -ing tail")
        case "rhetorical-setup": String(localized: "Rhetorical setup")
        case "false-range": String(localized: "Sweeping range")
        case "copula-avoidance": String(localized: "Inflated verb")
        case "inflated-significance": String(localized: "Inflated significance")
        case "vague-authority": String(localized: "Vague authority")
        case "stacked-hedge": String(localized: "Stacked hedge")
        case "staging": String(localized: "Staging phrase")
        case "arguing-with-no-one": String(localized: "Strawman setup")
        case "sales-language": String(localized: "Promotional tone")
        case "challenges-formula": String(localized: "Formulaic contrast")
        case "meta-commentary": String(localized: "Meta-commentary framing")
        case "anaphoric-summary": String(localized: "Summary wrap-up")
        case "vague-head-noun": String(localized: "Generic template noun")
        case "placeholder": String(localized: "Template placeholder")
        case "assistant-courtesy": String(localized: "Assistant courtesy")
        case traceID, "chatbot-residue": String(localized: "Chatbot leftover")
        case "cutoff-disclaimer": String(localized: "AI disclaimer")
        case "rule-of-three": String(localized: "Rule-of-three list")
        case "bold-lead-list": String(localized: "Bold-lead bullet template")
        case "repeated-opening": String(localized: "Repeated openings")
        case "em-dash": String(localized: "Heavy em-dash rhythm")
        case "uniform-rhythm": String(localized: "Uniform sentence rhythm")
        case "paragraph-uniformity": String(localized: "Uniform paragraph lengths")
        case "generic-content": String(localized: "Generic phrasing")
        default: patternID.replacingOccurrences(of: "-", with: " ")
        }
    }

    /// The rate from the patterns alone (evaluation).
    public static func patternScore(_ r: Report) -> Int { score(r, in: "").0 }

    static func score(_ r: Report, in ns: NSString, domain: WritingDomain = .general) -> (Int, [Kind: Int]) {
        var byKind: [Kind: Double] = [:]
        let per100 = 100 / Double(max(r.words, 50))
        for h in r.hits {
            var (kind, w) = weight(of: h.pattern)
            // Standard academic transitions are normal in scholarly prose; discount them in `.academic` domain.
            if domain == .academic, h.pattern == "stock-transition", NSMaxRange(h.range) <= ns.length {
                let matched = ns.substring(with: h.range).lowercased()
                if academicStandardTransitions.contains(matched) { w *= 0.45 }
            }
            byKind[kind, default: 0] += w * per100 * 10
        }
        var capped: [Kind: Int] = [:]
        var total = 0.0
        for (kind, raw) in byKind {
            let value = min(caps[kind] ?? 30, raw)
            capped[kind] = Int(value.rounded())
            total += value
        }
        // Several kinds of signal are needed; chat residue is the one exception.
        let soft = byKind.keys.filter { $0 != .residue }.count
        let hasResidue = byKind[.residue] != nil
        if !hasResidue, soft < 2 { total *= 0.5 }
        // Uniform sentences add a little, only on top of other signals and only with enough sentences to judge.
        if total >= 15, r.sentences.count >= 5, r.burstiness < 0.3 { total += 10 }
        // Uniform paragraph lengths add a little on top of existing signals across 3+ paragraphs.
        if total >= 15, let pu = r.paragraphUniformity, pu < 0.22 { total += 8 }
        // Very short snippets (< 35 words) without explicit chat residue are dampened to avoid false alarms.
        if !hasResidue, r.words < 35 {
            total *= 0.65 + 0.35 * (Double(r.words) / 35.0)
        }
        // Rich concrete human anchors (times, metrics, citations, contractions, quotes) gently dampen
        // borderline scores unless 3+ independent AI families or explicit chat residue fired.
        if !hasResidue, soft < 3, r.humanGroundings > 0 {
            let anchorRate = Double(r.humanGroundings) / Double(max(1, r.words)) * 100
            if anchorRate >= 3.0 {
                let credit = min(12.0, (anchorRate - 2.0) * 2.5)
                total = max(0, total - credit)
            }
        }
        return (Int(min(100, max(0, total)).rounded()), capped)
    }

    /// Computes calibrated per-sentence AI-style risk (0…100) using weighted hits, cross-family co-occurrence,
    /// domain discounting, per-sentence human-anchor dampening, and immediate-neighbor context clustering.
    static func assessSentences(_ r: Report, prose: String, in ns: NSString,
                                domain: WritingDomain = .general) -> [SentenceAssessment] {
        guard !r.sentences.isEmpty else { return [] }
        struct Draft {
            var range: NSRange
            var baseScore: Double
            var patternIDs: [String]
            var families: Set<Kind>
            var humanAnchors: Int
        }

        var drafts: [Draft] = []
        drafts.reserveCapacity(r.sentences.count)
        for s in r.sentences {
            let inSentence = r.hits.filter { NSIntersectionRange($0.range, s).length > 0 }
            var anchors = 0
            for re in humanAnchorPatterns {
                anchors += re.numberOfMatches(in: prose, range: s)
            }
            var seen = Set<String>()
            var ids: [String] = []
            var families = Set<Kind>()
            var weightedSum = 0.0
            for h in inSentence {
                if seen.insert(h.pattern).inserted { ids.append(h.pattern) }
                var (kind, w) = weight(of: h.pattern)
                families.insert(kind)
                if domain == .academic, h.pattern == "stock-transition", NSMaxRange(h.range) <= ns.length {
                    let matched = ns.substring(with: h.range).lowercased()
                    if academicStandardTransitions.contains(matched) { w *= 0.45 }
                }
                weightedSum += w
            }

            let hasResidue = families.contains(.residue)
            let softFamilies = families.filter { $0 != .residue }.count
            if !hasResidue, ids == ["assistant-courtesy"] {
                weightedSum *= 0.5
            }

            var base = 0.0
            if !inSentence.isEmpty {
                if hasResidue {
                    base = max(78.0, min(100.0, 68.0 + weightedSum * 8.0))
                } else {
                    if inSentence.count == 1, weightedSum < 1.1 {
                        // A single ordinary buzzword or transition alone must not mark a sentence risky.
                        base = weightedSum * 28.0
                    } else {
                        base = 24.0 + weightedSum * 16.0
                    }
                    if softFamilies >= 2 {
                        base += min(26.0, Double(softFamilies - 1) * 14.0)
                    }
                    if anchors > 0 {
                        var damp = min(18.0, Double(anchors) * 8.0)
                        if softFamilies >= 3 { damp *= 0.5 }
                        base = max(0.0, base - damp)
                    }
                }
            }
            drafts.append(Draft(range: s, baseScore: min(100.0, max(0.0, base)),
                                patternIDs: ids, families: families, humanAnchors: anchors))
        }

        // Second pass: adjacent high-risk sentences gently boost neighboring sentences that also carry signals
        // (never contaminates zero-signal human sentences).
        var out: [SentenceAssessment] = []
        out.reserveCapacity(drafts.count)
        for i in drafts.indices {
            let d = drafts[i]
            var boost = 0
            if !d.patternIDs.isEmpty, !d.families.contains(.residue) {
                var highNeighbors = 0
                if i > 0, drafts[i - 1].baseScore >= 65 { highNeighbors += 1 }
                if i + 1 < drafts.count, drafts[i + 1].baseScore >= 65 { highNeighbors += 1 }
                if highNeighbors == 1 { boost = 8 }
                else if highNeighbors >= 2 { boost = 14 }
            }
            let finalScore = Int(min(100.0, max(0.0, d.baseScore + Double(boost))).rounded())
            out.append(SentenceAssessment(
                range: d.range,
                score: finalScore,
                level: SentenceRiskLevel.from(score: finalScore),
                patternIDs: d.patternIDs,
                families: d.families,
                humanAnchors: d.humanAnchors,
                clusterBoost: boost))
        }
        return out
    }
}
