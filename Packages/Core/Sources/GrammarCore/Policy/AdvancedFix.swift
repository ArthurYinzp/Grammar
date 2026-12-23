import Foundation

/// The kinds of work the cloud review does beyond local correction (`AdvancedCheck`).
public enum AdvancedFixKind: String, CaseIterable, Hashable, Sendable {
    case clarity, academic, translation, longSentence = "long_sentence", grammar

    public var category: FixCategory {
        switch self {
        case .clarity: .clarity
        case .academic: .academic
        case .translation: .translation
        case .longSentence: .clarity
        case .grammar: .grammar
        }
    }

    public var severity: FixSeverity {
        switch self {
        case .grammar: .error
        case .translation: .error
        case .clarity, .longSentence, .academic: .suggestion
        }
    }

    /// A conservative local ranking prior. The app never treats an LLM's self-reported number as probability.
    public var defaultConfidence: Double {
        switch self {
        case .grammar: 0.82
        case .translation: 0.92
        case .academic: 0.76
        case .clarity, .longSentence: 0.72
        }
    }

    public var canAutoApply: Bool {
        switch self {
        case .grammar, .translation: true
        case .clarity, .longSentence, .academic: false
        }
    }
}

/// One suggestion from the cloud review, located in the text it was made for.
public struct AdvancedFix: Equatable, Sendable {
    public var edit: Edit
    public var kind: AdvancedFixKind
    /// The model's one-line reason (English).
    public var reason: String
    public var severity: FixSeverity
    public var confidence: Double
    public var alternatives: [String]
    public var canAutoApply: Bool

    public init(edit: Edit, kind: AdvancedFixKind, reason: String, severity: FixSeverity? = nil,
                confidence: Double? = nil, alternatives: [String] = [], canAutoApply: Bool? = nil) {
        self.edit = edit
        self.kind = kind
        self.reason = reason
        self.severity = severity ?? kind.severity
        self.confidence = min(1, max(0, confidence ?? kind.defaultConfidence))
        self.alternatives = alternatives
        self.canAutoApply = canAutoApply ?? kind.canAutoApply
    }
}
