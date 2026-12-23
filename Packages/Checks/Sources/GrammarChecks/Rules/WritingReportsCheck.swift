import Foundation
import GrammarCore

/// Offline, English-only writing reports inspired by the report views in mature editors: sentence variety, sticky
/// sentences (high glue-word density), overused words, repeated phrases/echoes, clichés, long paragraphs and the
/// local AI-style signal summary. It returns insights for the document panel and never edits text.
public struct WritingReportsCheck: Check {
    public init() {}

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .writingReports, output: .insight, scope: .document, trigger: .asYouType, engine: .rules,
                        privacy: .staysOnMac, priority: 3)
    }

    public struct Report: Equatable, Sendable {
        public struct RepeatedWord: Equatable, Sendable {
            public var word: String
            public var count: Int
            public var ranges: [NSRange]
        }

        public struct RepeatedPhrase: Equatable, Sendable {
            public var phrase: String
            public var count: Int
            public var ranges: [NSRange]
        }

        public var words = 0
        public var sentences = 0
        public var short = 0
        public var medium = 0
        public var long = 0
        public var veryLong = 0
        public var sticky: [NSRange] = []
        public var overused: [RepeatedWord] = []
        public var echoes: [RepeatedPhrase] = []
        public var cliches: [NSRange] = []
        public var longParagraphs: [NSRange] = []
        public var localAIScore = 0
        public var localAISentences: [NSRange] = []
        public var overall = 100
        public var varietyScore = 100
        public var conciseScore = 100
        public var repetitionScore = 100
        public var phrasingScore = 100
        public var paragraphScore = 100
        public var items: [String] = []
        public var highlights: [Insight.Highlight] = []

        public var insight: Insight {
            Insight(
                check: .writingReports,
                scores: [
                    .init(id: "writing", name: String(localized: "Writing report"), value: Double(overall),
                          detail: String(localized: "Local, English-only writing diagnostics")),
                    .init(id: "sentence-variety", name: String(localized: "Sentence variety"), value: Double(varietyScore),
                          detail: String(localized: "\(short) short · \(medium) medium · \(long) long · \(veryLong) very long")),
                    .init(id: "conciseness", name: String(localized: "Conciseness"), value: Double(conciseScore),
                          detail: String(localized: "\(sticky.count) sticky sentence(s)")),
                    .init(id: "repetition", name: String(localized: "Repetition"), value: Double(repetitionScore),
                          detail: String(localized: "\(overused.count) overused word(s), \(echoes.count) repeated phrase(s)")),
                    .init(id: "phrasing", name: String(localized: "Phrasing"), value: Double(phrasingScore),
                          detail: String(localized: "\(cliches.count) cliché(s)")),
                    .init(id: "paragraphs", name: String(localized: "Paragraphs"), value: Double(paragraphScore),
                          detail: String(localized: "\(longParagraphs.count) long paragraph(s)")),
                    .init(id: "ai-style-local", name: String(localized: "AI-style signals (local)"),
                          value: Double(localAIScore), detail: String(localized: "Local style patterns only; not an AI detector."),
                          lowerIsBetter: true),
                ],
                highlights: highlights,
                items: items)
        }
    }

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        guard input.insights else { return .empty }
        let report = Self.analyse(input.text)
        guard report.words >= 20 else { return .empty }
        var insight = report.insight
        if input.context.domain == .academic, let first = Self.significantWithoutStatistics(input.text).first {
            insight.items.append(String(localized: "“Significant” without a test result nearby: in academic writing it usually means statistically significant. If you mean large or important, say so."))
            insight.highlights.append(.init(range: first, kind: "significant", note: String(localized: "Is this statistically significant?")))
            insight.highlights.sort { $0.range.location < $1.range.location }
        }
        return CheckOutput(insights: [insight])
    }

    private static let significant = try! NSRegularExpression(pattern: #"\bsignificant(ly)?\b"#, options: .caseInsensitive)
    private static let statistics = try! NSRegularExpression(
        pattern: #"\bp\s*[<>=≤≥]|\d\s*%?\s*(CI|confidence)|\bCI\b|[<>=≤≥]\s*0?\.\d|\bstatistical|\b(t|F|z|r)\s*(\(|=)|χ"#)

    /// “Significant” in a sentence with no statistics in it or next to it. A note only: the word may be meant.
    static func significantWithoutStatistics(_ text: String) -> [NSRange] {
        let ns = text as NSString
        let sentences = TextUnits.sentences(in: text)
        let hasStatistics = sentences.map { statistics.firstMatch(in: text, range: $0) != nil }
        return sentences.indices.flatMap { i -> [NSRange] in
            let near = max(0, i - 1)...min(sentences.count - 1, i + 1)
            guard !near.contains(where: { hasStatistics[$0] }), NSMaxRange(sentences[i]) <= ns.length else { return [] }
            return significant.matches(in: text, range: sentences[i]).map(\.range)
        }
    }

    static let glueWords: Set<String> = ReadabilityCheck.stopwords.union([
        "that", "which", "who", "what", "how", "why", "when", "where", "if", "so", "because", "but", "or",
        "and", "to", "of", "in", "on", "for", "with", "at", "by", "from", "as", "is", "are", "was", "were",
        "be", "been", "being", "have", "has", "had", "do", "does", "did", "will", "would", "can", "could",
        "should", "may", "might", "must", "there", "here", "it", "this", "that", "these", "those", "i", "you",
        "he", "she", "we", "they", "me", "him", "her", "us", "them", "my", "your", "his", "its", "our",
        "their", "a", "an", "the", "about", "into", "over", "under", "between", "through", "during", "before",
        "after", "while", "than", "then", "also", "just", "very", "really", "quite", "some", "any", "all",
    ])

    static let clichePhrases = [
        "at the end of the day", "think outside the box", "low-hanging fruit", "touch base", "circle back",
        "move the needle", "game-changer", "game changer", "in today's fast-paced world", "needless to say",
        "when all is said and done", "last but not least", "it goes without saying", "beat around the bush",
        "bite the bullet", "hit the ground running", "on the same page", "piece of cake", "push the envelope",
        "take it to the next level", "in the grand scheme of things", "better late than never",
        "for all intents and purposes", "avoid like the plague", "cut corners",
    ]

    public static func analyse(_ text: String) -> Report {
        var r = Report()
        let ns = text as NSString
        let sentences = TextUnits.sentences(in: text)
        let readable = ReadabilityCheck.analyse(text)
        r.words = readable.words
        r.sentences = sentences.count
        guard r.words > 0, !sentences.isEmpty else { return r }

        var wordRanges: [(sentence: Int, range: NSRange, word: String)] = []
        for (index, sentence) in sentences.enumerated() {
            let s = ns.substring(with: sentence)
            let words = TextUnits.words(in: s)
            let n = words.count
            if n <= 10 { r.short += 1 }
            else if n <= 20 { r.medium += 1 }
            else if n < ReadabilityCheck.longSentence { r.long += 1 }
            else { r.veryLong += 1 }

            let sentenceWords = words.map { w -> String in
                let absolute = NSRange(location: sentence.location + w.location, length: w.length)
                let word = ns.substring(with: absolute).lowercased()
                wordRanges.append((index, absolute, word))
                return word
            }
            let glue = sentenceWords.filter { glueWords.contains($0) }.count
            if n >= 8, Double(glue) / Double(n) >= 0.5 { r.sticky.append(sentence) }
        }

        let used = [r.short, r.medium, r.long, r.veryLong].filter { $0 > 0 }.count
        let veryLongShare = Double(r.veryLong) / Double(max(1, r.sentences))
        let longShare = Double(r.long) / Double(max(1, r.sentences))
        r.varietyScore = clamp(100 - Int((veryLongShare * 90 + longShare * 30).rounded()) - (used <= 1 && r.sentences >= 5 ? 20 : 0))
        r.conciseScore = clamp(100 - Int((Double(r.sticky.count) / Double(max(1, r.sentences)) * 180).rounded()))

        if r.words >= 40 {
            var byWord: [String: [NSRange]] = [:]
            for entry in wordRanges where entry.word.count >= 4 && entry.word.allSatisfy(\.isLetter)
                && !glueWords.contains(entry.word) {
                byWord[entry.word, default: []].append(entry.range)
            }
            r.overused = byWord.filter { $0.value.count >= 4 }.map {
                Report.RepeatedWord(word: $0.key, count: $0.value.count, ranges: $0.value)
            }
                .sorted { $0.count == $1.count ? $0.word < $1.word : $0.count > $1.count }
            let extra = r.overused.reduce(0) { $0 + max(0, $1.count - 1) }
            r.repetitionScore = clamp(100 - r.overused.count * 10 - extra * 4)
        }

        if sentences.count >= 3 {
            struct EchoCandidate { var count = 0; var ranges: [NSRange] = []; var sentenceSet: Set<Int> = [] }
            var candidates: [String: EchoCandidate] = [:]
            for (index, _) in sentences.enumerated() {
                let entries = wordRanges.filter { $0.sentence == index }
                guard entries.count >= 3 else { continue }
                for i in 0...(entries.count - 3) {
                    let words = (i..<(i + 3)).map { entries[$0].word }
                    guard words.allSatisfy({ $0.allSatisfy(\.isLetter) }), words.contains(where: { !glueWords.contains($0) })
                    else { continue }
                    let key = words.joined(separator: " ")
                    let range = NSUnionRange(entries[i].range, entries[i + 2].range)
                    var c = candidates[key] ?? EchoCandidate()
                    c.count += 1
                    c.ranges.append(range)
                    c.sentenceSet.insert(index)
                    candidates[key] = c
                }
            }
            var repeated: [Report.RepeatedPhrase] = []
            for (phrase, value) in candidates where value.sentenceSet.count >= 2 {
                repeated.append(.init(phrase: phrase, count: value.count, ranges: value.ranges))
            }
            repeated.sort { $0.count == $1.count ? $0.phrase < $1.phrase : $0.count > $1.count }
            r.echoes = Array(repeated.prefix(6))
            let duplicateEchoes = r.echoes.reduce(0) { $0 + max(0, $1.count - 1) }
            r.repetitionScore = clamp(r.repetitionScore - min(40, duplicateEchoes * 8))
        }

        for phrase in clichePhrases {
            r.cliches += PhraseRule(phrase, "", "").matches(in: text).map { $0.range }
        }
        r.cliches.sort { $0.location < $1.location }
        r.phrasingScore = clamp(100 - r.cliches.count * 12)

        let paragraphs = Paragraphs.ranges(in: text)
        for p in paragraphs {
            if TextUnits.words(in: ns.substring(with: p)).count > 120 { r.longParagraphs.append(p) }
        }
        r.paragraphScore = clamp(100 - r.longParagraphs.count * 15)

        let ai = AIStyleSignals.analyse(text)
        r.localAIScore = ai.score
        r.localAISentences = ai.flaggedSentences
        r.overall = clamp(Int((Double(r.varietyScore) * 0.22 + Double(r.conciseScore) * 0.22
                              + Double(r.repetitionScore) * 0.20 + Double(r.phrasingScore) * 0.18
                              + Double(r.paragraphScore) * 0.18).rounded()))

        r.items.append(String(localized: "Sentence lengths: \(r.short) short · \(r.medium) medium · \(r.long) long · \(r.veryLong) very long."))
        r.items.append(String(localized: "Sticky sentences: \(r.sticky.count). They have a high share of glue words."))
        if !r.overused.isEmpty {
            let words = r.overused.prefix(5).map { "\($0.word) ×\($0.count)" }.joined(separator: ", ")
            r.items.append(String(localized: "Overused words:") + " " + words)
        }
        if !r.echoes.isEmpty {
            let phrases = r.echoes.prefix(4).map { "“\($0.phrase)” ×\($0.count)" }.joined(separator: ", ")
            r.items.append(String(localized: "Repeated phrases:") + " " + phrases)
        }
        if !r.cliches.isEmpty { r.items.append(String(localized: "\(r.cliches.count) common cliché(s) found.")) }
        if !r.longParagraphs.isEmpty { r.items.append(String(localized: "\(r.longParagraphs.count) paragraph(s) exceed 120 words.")) }
        r.items.append(String(localized: "Local AI-style signals: \(r.localAIScore)/100. This is a style estimate, not proof."))

        r.highlights += r.sticky.prefix(8).map {
            .init(range: $0, kind: "sticky", note: String(localized: "Sticky sentence: trim glue words or move the main point earlier."))
        }
        for group in r.overused.prefix(5) {
            for range in group.ranges.dropFirst().prefix(6) {
                r.highlights.append(.init(range: range, kind: "overused",
                                          note: String(localized: "“\(group.word)” appears \(group.count) times in this document.")))
            }
        }
        for echo in r.echoes.prefix(4) {
            for range in echo.ranges.prefix(3) {
                r.highlights.append(.init(range: range, kind: "echo",
                                          note: String(localized: "Repeated phrase “\(echo.phrase)” appears \(echo.count) times.")))
            }
        }
        r.highlights += r.cliches.prefix(10).map {
            .init(range: $0, kind: "cliche", note: String(localized: "Cliché: consider a more specific phrase."))
        }
        r.highlights += r.longParagraphs.prefix(4).map {
            .init(range: $0, kind: "paragraph", note: String(localized: "Long paragraph: split it or move supporting detail into bullets."))
        }
        r.highlights += r.localAISentences.prefix(6).map {
            .init(range: $0, kind: "ai-local", note: String(localized: "Local style patterns here resemble common machine-written phrasing."))
        }
        r.highlights = Array(r.highlights.sorted { $0.range.location < $1.range.location }.prefix(40))
        r.items = Array(r.items.prefix(9))
        return r
    }

    private static func clamp(_ n: Int) -> Int { min(100, max(0, n)) }
}
