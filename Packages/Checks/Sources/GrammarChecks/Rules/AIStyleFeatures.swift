import Foundation
import GrammarCore

/// What the local AI-style model reads from a text: its words, word pairs and punctuation (`tokens`), and a few
/// measurements of word variety, sentence length and word choice (`values`). Every measurement is corrected for length, so
/// a sentence and an essay can be compared.
public enum AIStyleFeatures {
    public static let names = [
        "wordLength", "longWords", "variety", "singleWords", "sentenceLength", "sentenceVariation", "shortestSentence",
        "longestSentence", "functionWords", "commas", "ingTails", "pairs",
    ]

    public struct Measured: Equatable, Sendable {
        /// Lower-case words and punctuation marks. Names inside a sentence are "A" and numbers "0", so a topic can't decide.
        public var tokens: [String]
        /// In the order of `names`.
        public var values: [Double]
        public var words: Int
    }

    private static let token = try! NSRegularExpression(pattern: #"\p{L}+(?:'\p{L}+)*|\d+(?:[.,]\d+)*|\n+|[^\w\s]"#)
    private static let ingTail = try! NSRegularExpression(pattern: #",\s+(?:\p{Ll}+ly\s+)?\p{Ll}{3,}ing\b"#)
    private static let pair = try! NSRegularExpression(pattern: #"\b\p{Ll}{4,} and \p{Ll}{4,}\b"#)
    private static let smallWords = Set("""
        the of and a to in is was it for on with as that at by this be from are or an not but his her he she they we you i \
        their its which have has had were been will would can could should do does did if when who what there them my your \
        our me him us so than then no all any some just about into over also more most out up only
        """.split(separator: " ").map(String.init))

    /// The paragraphs that are running prose. CVs, reference lists, notes and headings have few small words, so they would
    /// measure as dense, even and machine-like, whoever wrote them: a text that is mostly that holds none. One short line
    /// counts when it reads as prose.
    static func runningProse(_ text: String) -> String {
        let ns = text as NSString
        var kept: [String] = [], short: [String] = []
        var all = 0, long = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { paragraph, _, _, _ in
            guard let paragraph else { return }
            let units = paragraph as NSString
            let words = TextUnits.words(in: paragraph).map { units.substring(with: $0).lowercased() }
            all += words.count
            let small = words.reduce(0) { $0 + (WritingReportsCheck.glueWords.contains($1) ? 1 : 0) }
            guard Double(small) >= 0.22 * Double(words.count), words.count >= AIRateScale.minWords else { return }
            if words.count >= 8 {
                kept.append(paragraph)
                long += words.count
            } else {
                short.append(paragraph)
            }
        }
        if kept.isEmpty { return short.joined(separator: "\n") }
        return long >= 50 || 2 * long >= all ? kept.joined(separator: "\n") : ""
    }

    static func tokens(in prose: String) -> [String] {
        // How a mark is typed says which editor wrote it, not who: every quote, dash and ellipsis has one form.
        var text = prose.replacingOccurrences(of: " ?(—|–{2,}|-{2,}| [–-] ) ?", with: " — ", options: .regularExpression)
        for (typed, plain) in [("’", "'"), ("‘", "'"), ("“", "\""), ("”", "\""), ("–", "-"), ("\u{2011}", "-"), ("…", "..."), ("''", "\""), ("``", "\"")] {
            text = text.replacingOccurrences(of: typed, with: plain)
        }
        let ns = text as NSString
        var out: [String] = []
        var sentenceStart = true
        token.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            let word = ns.substring(with: match.range)
            guard let first = word.first, first != "\n" else { return sentenceStart = true }
            if first.isLetter {
                let lower = word.lowercased()
                let name = first.isUppercase && !sentenceStart && lower != "i" && !lower.hasPrefix("i'")
                out.append(name ? "A" : lower)
                sentenceStart = false
            } else if first.isNumber {
                out.append("0")
                sentenceStart = false
            } else {
                out.append(word)
                if [".", "!", "?"].contains(word) { sentenceStart = true }
            }
        }
        return out
    }

    /// From this many words a text is rated by its passages of about `passageWords`: one machine-written part among others
    /// disappears in the measurements of the whole.
    static let longWords = 600
    static let passageWords = 200

    /// The passages of a long text, whole sentences each; empty for a shorter one.
    static func passages(_ text: String) -> [Measured] {
        let prose = runningProse(text)
        let ns = prose as NSString
        let sentences = TextUnits.sentences(in: prose).map { (range: $0, words: TextUnits.words(in: ns.substring(with: $0)).count) }
        guard sentences.reduce(0, { $0 + $1.words }) >= longWords else { return [] }
        var ranges: [NSRange] = [], words = 0
        for s in sentences {
            if let last = ranges.last, words + s.words <= passageWords {
                ranges[ranges.count - 1] = NSUnionRange(last, s.range)
                words += s.words
            } else {
                ranges.append(s.range)
                words = s.words
            }
        }
        // A short rest belongs to the passage before it.
        if words < passageWords / 3, ranges.count > 1 {
            let rest = ranges.removeLast()
            ranges[ranges.count - 1] = NSUnionRange(ranges[ranges.count - 1], rest)
        }
        return ranges.compactMap { measure(ns.substring(with: $0)) }
    }

    /// nil when the text holds no running prose.
    public static func measure(_ text: String) -> Measured? {
        let prose = runningProse(text)
        let ns = prose as NSString
        let all = NSRange(location: 0, length: ns.length)
        let tokens = tokens(in: prose)
        let words = tokens.filter { $0.first!.isLetter || $0 == "0" }
        let spelled = words.filter { $0 != "A" && $0 != "0" }
        guard words.count >= AIRateScale.minWords, !spelled.isEmpty else { return nil }
        let n = Double(words.count)

        // Word variety in windows of 25 words; a shorter text is compared with what its length lets expect.
        let window = 25
        var variety: Double
        if words.count >= window {
            var sum = 0.0, windows = 0.0
            for start in stride(from: 0, through: words.count - window, by: 5) {
                sum += Double(Set(words[start..<(start + window)]).count)
                windows += 1
            }
            variety = sum / windows / Double(window) - 0.88
        } else {
            variety = Double(Set(words).count) / n - (1 - 0.0048 * n)
        }
        variety *= min(1, n / 150).squareRoot()
        let head = words.prefix(100)
        let once = Dictionary(head.map { ($0, 1) }, uniquingKeysWith: +).values.reduce(0) { $0 + ($1 == 1 ? 1 : 0) }

        let lengths = TextUnits.sentences(in: prose).map { Double(TextUnits.words(in: ns.substring(with: $0)).count) }.filter { $0 > 0 }
        let count = Double(max(1, lengths.count))
        let mean = max(1, lengths.reduce(0, +) / count)
        let deviation = (lengths.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count).squareRoot()
        // Two sentences say nothing about variation; the more there are, the more it counts.
        let trust = lengths.count > 2 ? count / (count + 4) : 0

        return Measured(tokens: tokens, values: [
            Double(spelled.reduce(0) { $0 + $1.count }) / Double(spelled.count),
            Double(spelled.reduce(0) { $0 + ($1.count >= 8 ? 1 : 0) }) / Double(spelled.count),
            variety,
            Double(once) / Double(head.count) + 0.13 * log(Double(head.count) / 50),
            log(mean),
            (deviation / mean - 0.45) * trust,
            ((lengths.min() ?? mean) / mean - 0.4) * trust,
            ((lengths.max() ?? mean) / mean - 1.8) * trust,
            Double(words.reduce(0) { $0 + (smallWords.contains($1) ? 1 : 0) }) / n,
            Double(tokens.reduce(0) { $0 + ($1 == "," ? 1 : 0) }) / count,
            Double(ingTail.numberOfMatches(in: prose, range: all)) / count,
            Double(pair.numberOfMatches(in: prose, range: all)) / n * 100,
        ], words: words.count)
    }
}

/// A logistic model over `AIStyleFeatures`: a weight for each of a few thousand words and word pairs, and one for each
/// measurement. Fitted offline by `eval/ai_style_fit.py`, which also measures it on genres, writers and model families it
/// never saw. The numbers are in `Resources/AIStyle/model.json`.
struct AIStyleModel: Decodable {
    struct Feature: Decodable {
        var weight, mean, sd: Double
    }
    /// The raw value a text of `words` words needs: `base + slope / √words`. Short texts vary more, so they need more.
    struct Threshold: Decodable {
        var base, slope: Double
        func value(words: Int) -> Double { base + slope / Double(max(AIRateScale.minWords, words)).squareRoot() }
    }
    var features: [String: Feature]
    /// Words, punctuation and pairs of them ("not just"), in thousandths.
    var terms: [String: Int]
    var bias: Double
    /// Set so that about 5 and 1 in 100 human texts reach them; they become 30 (“some”) and 65 (“strong”).
    var some, strong: Threshold

    static let bundled: AIStyleModel? = BundledResources.directory("AIStyle")
        .flatMap { try? Data(contentsOf: $0.appendingPathComponent("model.json")) }
        .flatMap { try? JSONDecoder().decode(AIStyleModel.self, from: $0) }

    private func values(_ m: AIStyleFeatures.Measured) -> [(name: String, value: Double)] {
        zip(AIStyleFeatures.names, m.values).compactMap { name, v in
            features[name].map { (name, min(3, max(-3, (v - $0.mean) / $0.sd)) * $0.weight) }
        }
    }

    private func words(_ m: AIStyleFeatures.Measured) -> [(term: String, value: Double)] {
        var counts: [String: Int] = [:]
        var last = "^"
        for t in m.tokens {
            counts[t, default: 0] += 1
            counts[last + " " + t, default: 0] += 1
            last = t
        }
        let scale = 1 / Double(max(1, m.tokens.count)).squareRoot() / 1000
        return counts.compactMap { term, n in terms[term].map { (term, Double($0) * log1p(Double(n)) * scale) } }
    }

    func raw(_ m: AIStyleFeatures.Measured) -> Double {
        values(m).reduce(bias) { $0 + $1.value } + words(m).reduce(0) { $0 + $1.value }
    }

    /// The higher half of the passages of a long text reaches a value by chance more often than one text of its length:
    /// its mean is held to the limits of a text of this many words.
    static let passageLimitWords = 100

    /// 0…100 on the scale of `AIRateScale`. A long text comes with its `passages`: the mean of the higher half counts.
    func score(_ m: AIStyleFeatures.Measured, passages: [AIStyleFeatures.Measured] = []) -> Int {
        let high = passages.map(raw).sorted(by: >).prefix((passages.count + 1) / 2)
        let raw = high.isEmpty ? raw(m) : high.reduce(0, +) / Double(high.count)
        let words = high.isEmpty ? m.words : Self.passageLimitWords
        let some = some.value(words: words), strong = strong.value(words: words)
        let step = raw < some ? 30 * (raw - some + 5) / 5
            : raw < strong ? 30 + 35 * (raw - some) / (strong - some) : 65 + 35 * (raw - strong) / 4
        return Int(min(100, max(0, step)).rounded(.down))
    }

    /// What raised the score most, in words: three at most.
    func reasons(_ m: AIStyleFeatures.Measured) -> [String] {
        let favored = words(m).filter { $0.value > 0.04 && $0.term.count >= 6 && $0.term.allSatisfy(\.isLetter) }
            .sorted { ($0.value, $1.term) > ($1.value, $0.term) }.prefix(3).map { "“\($0.term)”" }
        var out = favored.count < 2 ? []
            : [String(localized: "words that chat models favor (\(favored.joined(separator: ", ")))")]
        out += values(m).filter { $0.value >= 0.15 }.sorted { $0.value > $1.value }.compactMap { Self.label($0.name) }
        var seen = Set<String>()
        return Array(out.filter { seen.insert($0).inserted }.prefix(3))
    }

    private static func label(_ name: String) -> String? {
        switch name {
        case "variety", "singleWords": String(localized: "hardly any word is repeated")
        case "sentenceVariation", "shortestSentence", "longestSentence": String(localized: "sentences of very even length")
        case "wordLength", "longWords": String(localized: "many long words")
        case "ingTails": String(localized: "comments tacked on with “-ing”")
        case "pairs": String(localized: "many paired words (“X and Y”)")
        case "commas": String(localized: "many commas")
        default: nil
        }
    }
}
