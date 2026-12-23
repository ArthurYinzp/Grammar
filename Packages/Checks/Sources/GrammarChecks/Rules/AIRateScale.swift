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
    /// The local score from which the text itself backs up a high score of the model's.
    static let localSupport = someFrom

    public static func words(in text: String) -> Int { TextUnits.words(in: text).count }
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

    public static var caveat: String {
        String(localized: "An estimate from writing style, not proof. Lightly AI-edited text usually can't be told apart from human writing.")
    }

    public static var tooShort: String { String(localized: "Not enough text: an AI rate needs at least \(minWords) words.") }
}
