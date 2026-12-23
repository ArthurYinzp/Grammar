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
