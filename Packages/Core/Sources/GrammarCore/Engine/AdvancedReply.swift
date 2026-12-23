import Foundation

/// How machine-written a text reads, from the cloud review: a score from 0 to 100 and the sentences that read most
/// machine-written. A style judgement by a language model, not proof: the UI says so.
public struct AIRate: Equatable, Sendable {
    public var score: Int
    /// Ranges in the text that was rated.
    public var sentences: [NSRange]
    /// UTF-16 units of text the score is based on (weights paragraphs when they are combined).
    public var weight: Int

    public init(score: Int, sentences: [NSRange] = [], weight: Int = 0) {
        self.score = min(100, max(0, score))
        self.sentences = sentences
        self.weight = weight
    }

    /// Paragraph rates joined into one for the whole text, weighted by length. Nil when nothing was rated.
    public static func combined(_ rates: [AIRate]) -> AIRate? {
        let total = rates.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        let score = rates.reduce(0.0) { $0 + Double($1.score) * Double($1.weight) } / Double(total)
        return AIRate(score: Int(score.rounded()), sentences: rates.flatMap(\.sentences), weight: total)
    }
}

/// The model's JSON, as parsed: quotes, not ranges yet.
public struct AdvancedReply: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var original: String
        public var replacement: String
        public var kind: AdvancedFixKind
        public var reason: String
        public var severity: FixSeverity
        public var confidence: Double
        public var alternatives: [String]
        public var canAutoApply: Bool

        public init(original: String, replacement: String, kind: AdvancedFixKind, reason: String,
                    severity: FixSeverity? = nil, confidence: Double? = nil, alternatives: [String] = [],
                    needsReview: Bool = false) {
            self.original = original
            self.replacement = replacement
            self.kind = kind
            self.reason = reason
            self.severity = severity ?? kind.severity
            self.confidence = min(1, max(0, confidence ?? kind.defaultConfidence))
            self.alternatives = alternatives
            self.canAutoApply = kind.canAutoApply && !needsReview
        }
    }

    public var items: [Item]
    public var aiScore: Int?
    public var aiSentences: [String]

    /// Parses the reply. Tolerates a code fence around the JSON and unknown keys; an item with an unknown type or
    /// a missing field is left out. Nil when the reply isn't a JSON object.
    public static func parse(_ raw: String) -> AdvancedReply? {
        guard let json = LLMJSON.object(raw) else { return nil }
        let items = SuggestedFix.items(json).compactMap { f in
            AdvancedFixKind(rawValue: f.type).map {
                Item(original: f.original, replacement: f.replacement, kind: $0, reason: f.reason, severity: f.severity,
                     confidence: f.confidence, alternatives: f.alternatives, needsReview: f.needsReview)
            }
        }
        let rate = json["ai_rate"] as? [String: Any]
        let score = (rate?["score"] as? NSNumber)?.intValue ?? Int(rate?["score"] as? String ?? "")
        return AdvancedReply(items: items, aiScore: score.map { min(100, max(0, $0)) },
                             aiSentences: rate?["sentences"] as? [String] ?? [])
    }
}
