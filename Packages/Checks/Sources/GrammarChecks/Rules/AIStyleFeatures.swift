import Foundation
import GrammarCore

/// The measurements behind the local AI-style estimate, all independent of length: rates per 100 words, shares, and word
/// variety in windows of 50 words. The research they follow: chat models write more participial tails and paired phrases,
/// vary words more and sentence length less, than people do in the same genre. Nominalizations, passives, triads,
/// contractions, dashes and “that” clauses were tried too and added nothing on held-out text.
public enum AIStyleFeatures {
    public static let names = [
        "variety", "sentenceVariation", "ingTails", "pairs", "stockWords", "commonAIWords", "commas", "functionWords",
    ]

    /// Words that chat models of 2025 and 2026 use more than people do. Only their density counts.
    private static let commonAIWords: Set<String> = [
        "across", "additionally", "comprehensive", "crucial", "enhancing", "enhance", "enhances", "exhibited", "insights",
        "notably", "particularly", "within", "underscore", "underscores", "underscoring", "emphasize", "emphasizes",
        "emphasizing", "emphasise", "emphasises", "emphasising", "establish", "establishes", "establishing", "rigor", "rigour",
        "underexplored", "ensuring", "ensures", "nuanced", "broader", "framework", "meaningful", "shaped", "shaping", "reflects",
        "reflecting", "highlights", "highlighting", "significant", "significantly", "ongoing", "enduring", "distinct",
    ]
    private static let ingTail = try! NSRegularExpression(pattern: #",\s+(?:\p{Ll}+ly\s+)?\p{Ll}{3,}ing\b"#)
    private static let pair = try! NSRegularExpression(pattern: #"\b(\p{L}{4,}) and (\p{L}{4,})\b"#)

    /// The paragraphs that are running prose. CVs, reference lists, notes and headings have few small words, so they would
    /// measure as dense, even and machine-like, whoever wrote them.
    static func runningProse(_ text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { paragraph, range, _, _ in
            let words = TextUnits.words(in: paragraph ?? "").map { (paragraph! as NSString).substring(with: $0).lowercased() }
            let small = words.reduce(0) { $0 + (WritingReportsCheck.glueWords.contains($1) ? 1 : 0) }
            if words.count >= 8, Double(small) >= 0.22 * Double(words.count) { out.append(range) }
        }
        return out
    }

    /// Values in the order of `names`, for the running prose of `text`; nil when that is too short to measure.
    public static func values(of text: String, hits: [AIStyleSignals.Hit]) -> [Double]? {
        let kept = runningProse(text)
        let hits = hits.filter { h in kept.contains { NSLocationInRange(h.range.location, $0) } }
        let prose = kept.map { (text as NSString).substring(with: $0) }.joined(separator: "\n")
        let ns = prose as NSString
        let all = NSRange(location: 0, length: ns.length)
        let words = TextUnits.words(in: prose).map { ns.substring(with: $0).lowercased() }
        guard words.count >= AIRateScale.minWords else { return nil }
        let per100 = 100 / Double(words.count)
        func share(_ test: (String) -> Bool) -> Double { Double(words.reduce(0) { $0 + (test($1) ? 1 : 0) }) * per100 }

        let window = min(50, words.count)
        var variety = 0.0, windows = 0.0
        for start in stride(from: 0, through: words.count - window, by: 10) {
            variety += Double(Set(words[start..<(start + window)]).count) / Double(window)
            windows += 1
        }
        let lengths = TextUnits.sentences(in: prose).map { Double(TextUnits.words(in: ns.substring(with: $0)).count) }.filter { $0 > 0 }
        let mean = lengths.reduce(0, +) / Double(max(1, lengths.count))
        let deviation = (lengths.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, lengths.count))).squareRoot()
        let stock = hits.reduce(0.0) { sum, h in
            let w = AIStyleSignals.weight(of: h.pattern)
            return sum + (w.kind == .lexical ? w.weight : 0)
        }
        let pairs = pair.matches(in: prose, range: all).filter { m in
            !WritingReportsCheck.glueWords.contains(ns.substring(with: m.range(at: 1)).lowercased())
                && !WritingReportsCheck.glueWords.contains(ns.substring(with: m.range(at: 2)).lowercased())
        }
        return [
            variety / max(1, windows),
            mean > 0 ? deviation / mean : 0,
            Double(ingTail.numberOfMatches(in: prose, range: all)) * per100,
            Double(pairs.count) * per100,
            stock * per100,
            share(commonAIWords.contains),
            Double(prose.reduce(0) { $0 + ($1 == "," ? 1 : 0) }) * per100,
            share(WritingReportsCheck.glueWords.contains),
        ]
    }
}

/// A small logistic model over `AIStyleFeatures`, fitted offline (`eval/ai_style_fit.py`, which also prints how it does on
/// held-out genres and model families). The numbers are in `Resources/AIStyle/model.json`.
struct AIStyleModel: Decodable {
    struct Feature: Decodable {
        var weight, mean, sd: Double
        /// Larger values count as this one, so a single odd measurement can't decide.
        var cap: Double
    }
    var features: [String: Feature]
    var bias: Double
    /// Raw values that become 30 (“some”) and 65 (“strong”) on the 0…100 scale.
    var some, strong: Double

    static let bundled: AIStyleModel? = BundledResources.directory("AIStyle")
        .flatMap { try? Data(contentsOf: $0.appendingPathComponent("model.json")) }
        .flatMap { try? JSONDecoder().decode(AIStyleModel.self, from: $0) }

    private func contributions(_ values: [Double]) -> [(name: String, value: Double)] {
        zip(AIStyleFeatures.names, values).compactMap { name, v in
            features[name].map { (name, (min(v, $0.cap) - $0.mean) / $0.sd * $0.weight) }
        }
    }

    /// 0…100 on the scale of `AIRateScale`.
    func score(_ values: [Double]) -> Int {
        let raw = contributions(values).reduce(bias) { $0 + $1.value }
        let step = raw < some ? 30 * (raw + 2) / (some + 2)
            : raw < strong ? 30 + 35 * (raw - some) / (strong - some) : 65 + 35 * (raw - strong) / 3
        return Int(min(100, max(0, step)).rounded(.down))
    }

    /// What raised the score most, in words: three at most, each once (two measurements share a wording).
    func reasons(_ values: [Double]) -> [String] {
        var seen = Set<String>()
        return Array(contributions(values).filter { $0.value >= 0.4 }.sorted { $0.value > $1.value }
            .compactMap { Self.label($0.name) }.filter { seen.insert($0).inserted }.prefix(3))
    }

    private static func label(_ name: String) -> String? {
        switch name {
        case "variety": String(localized: "hardly any word is repeated")
        case "sentenceVariation": String(localized: "sentences of very even length")
        case "ingTails": String(localized: "comments tacked on with “-ing”")
        case "pairs": String(localized: "many paired words (“X and Y”)")
        case "stockWords", "commonAIWords": String(localized: "many words that chat models favor")
        case "commas": String(localized: "many commas")
        case "functionWords": String(localized: "dense wording with few small words")
        default: nil
        }
    }
}
