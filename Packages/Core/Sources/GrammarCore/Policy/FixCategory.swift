import Foundation

/// What kind of mistake a fix corrects (design_code.md §5.9). Drives the chip, the underline color
/// and the reason line.
///
/// Named `FixCategory` rather than `Category`: the ObjectiveC module already exports a `Category`
/// type, which would make the name ambiguous in the app target.
public enum FixCategory: String, CaseIterable, Sendable {
    case spelling, grammar, clarity, punctuation, rewrite
    /// Dual mode, from the cloud review only (`AdvancedCheck`): wording too informal for academic writing.
    case academic
    /// Dual mode, from the cloud review only: Chinese inside English text, put into English.
    case translation
    /// Checks (`GrammarChecks`): tone that misses the target, non-native phrasing, non-inclusive wording, hard-to-read
    /// text, citation style, and the user's style guide. Never produced by the diff classifier.
    case tone, fluency, inclusive, readability, citation, style
    /// Wording that reads machine-written (`AIStyleSignals`, the DeepSeek judge): a more natural rewrite.
    case aiStyle

    /// Display name for the chip ("Spelling", …).
    public var title: String {
        switch self {
        case .spelling: return String(localized: "Spelling")
        case .grammar: return String(localized: "Grammar")
        case .clarity: return String(localized: "Clarity")
        case .punctuation: return String(localized: "Punctuation")
        case .rewrite: return String(localized: "Rewrite")
        case .academic: return String(localized: "Academic")
        case .translation: return String(localized: "Translation")
        case .tone: return String(localized: "Tone")
        case .fluency: return String(localized: "Fluency")
        case .inclusive: return String(localized: "Inclusive language")
        case .readability: return String(localized: "Readability")
        case .citation: return String(localized: "Citation")
        case .style: return String(localized: "Style guide")
        case .aiStyle: return String(localized: "AI style")
        }
    }

    /// Wording or presentation choices beyond correctness: clarity, style, tone, fluency and the like.
    /// Spelling, grammar, punctuation and translation stay on when Improve is off.
    public var isImprovement: Bool {
        switch self {
        case .spelling, .grammar, .punctuation, .translation:
            return false
        case .clarity, .rewrite, .academic, .tone, .fluency, .inclusive, .readability, .citation, .style, .aiStyle:
            return true
        }
    }
}
