import Foundation
import GrammarCore

/// How an AI rate may be read: from which length, in which words, and what it takes to say “strong”. One place for the
/// document panel, the paragraph action and the review card.
public enum AIRateScale {
    /// Fewer words get no rate at all: short text can't be told apart.
    public static let minWords = 50
    /// Below this the rate is marked as uncertain.
    public static let confidentWords = 150
    public static let someFrom = 30
    public static let strongFrom = 65
    /// The rate from which a review marks the quoted sentences in the field.
    public static let highlightFrom = 50
    /// The local score from which the text itself backs up a high score of the model's.
    static let localSupport = someFrom

    /// The words an AI rate is based on: code and links don't count.
    public static func words(in text: String) -> Int { AIStyleSignals.proseWords(in: text) }
    public static func isLongEnough(_ text: String) -> Bool { words(in: text) >= minWords }

    public static func band(_ score: Int) -> String {
        switch score {
        case ..<someFrom: String(localized: "Few AI signs")
        case someFrom..<strongFrom: String(localized: "Some AI signs")
        default: String(localized: "Strong AI signs")
        }
    }

    /// A model's opinion alone never makes “strong”: the local signals must point the same way.
    public static func capped(_ score: Int, local: AIStyleSignals.Report) -> Int {
        let supported = local.kinds.contains(.residue) || local.score >= localSupport
        return supported ? score : min(score, strongFrom - 1)
    }

    /// The model's score as far as it counts: without a sentence it quoted from the text, it can't raise the rate above
    /// what the local signals support.
    public static func supported(_ score: Int, quoted: Bool, local: AIStyleSignals.Report) -> Int {
        quoted ? score : min(score, local.score)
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

    public static var tooShort: String { String(localized: "Needs at least \(minWords) words") }
}
