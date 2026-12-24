import Foundation
import GrammarCore

/// How an AI rate may be read: from which length, in which words, and what it takes to say “strong”. One place for the
/// document panel, the paragraph action and the review card.
public enum AIRateScale {
    /// A word or two hold nothing to rate; every sentence gets a rate.
    public static let minWords = 3
    /// Below this no rate says “strong”: human and machine sentences are too much alike.
    public static let strongWords = 50
    /// Below this the rate is marked as uncertain.
    public static let confidentWords = 150
    public static let someFrom = 30
    public static let strongFrom = 65
    /// The rate from which a review marks the quoted sentences in the field.
    public static let highlightFrom = 50
    /// How much DeepSeek's opinion counts next to the local model. Measured (eval/README.md): alone it tells people and
    /// machines apart less well than the local model does, and a larger share made the rate worse.
    static let judgeShare = 0.2

    /// The words an AI rate is based on: code and links don't count.
    public static func words(in text: String) -> Int { AIStyleSignals.proseWords(in: text) }
    public static func canRate(_ text: String) -> Bool { words(in: text) >= minWords }

    public static func band(_ score: Int) -> String {
        switch score {
        case ..<someFrom: String(localized: "Few AI signs")
        case someFrom..<strongFrom: String(localized: "Some AI signs")
        default: String(localized: "Strong AI signs")
        }
    }

    /// The one AI rate: the local model's, moved a little by DeepSeek's `judge` score. Without a sentence quoted from the
    /// text, DeepSeek can't raise it. Chat leftovers are always “strong”.
    public static func blend(local: AIStyleSignals.Report, judge: Int, quoted: Bool) -> Int {
        let judge = quoted ? min(100, max(0, judge)) : min(max(0, judge), local.score)
        let score = Int((judgeShare * Double(judge) + (1 - judgeShare) * Double(local.score)).rounded())
        let residue = local.kinds.contains(.residue)
        return capped(residue ? max(score, local.score, strongFrom) : score, words: local.words, residue: residue)
    }

    /// Short text never says “strong”, unless it holds chat leftovers.
    static func capped(_ score: Int, words: Int, residue: Bool) -> Int {
        words >= strongWords || residue ? score : min(score, strongFrom - 1)
    }

    /// Next to every rate.
    public static var estimate: String { String(localized: "Estimate, not proof") }

    /// The tooltip of a rate.
    public static var about: String {
        String(localized: "Estimated from writing style. Lightly AI-edited text usually can't be told apart from human writing. Simple or non-native English is not a sign of AI.")
    }

    /// "Some AI signs · Low confidence (90 words) · Estimate, not proof"
    public static func detail(_ score: Int, words: Int) -> String {
        ([band(score)] + (words < confidentWords ? [String(localized: "Low confidence (\(words) words)")] : []) + [estimate])
            .joined(separator: " · ")
    }

    public static var nothingToRate: String { String(localized: "Nothing to rate") }
}
