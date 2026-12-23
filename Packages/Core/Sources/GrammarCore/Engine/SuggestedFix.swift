import Foundation

/// One item of a review reply (`"fixes": [{original, replacement, type, reason, …}]`), as the model wrote it: quotes,
/// not ranges yet. Shared by the cloud review (`AdvancedReply`) and the composed span checks.
public struct SuggestedFix: Equatable, Sendable {
    public var original: String
    public var replacement: String
    public var type: String
    public var reason: String
    public var severity: FixSeverity?
    public var confidence: Double?
    public var alternatives: [String]
    public var needsReview: Bool

    public init(original: String, replacement: String, type: String, reason: String,
                severity: FixSeverity? = nil, confidence: Double? = nil,
                alternatives: [String] = [], needsReview: Bool = false) {
        self.original = original
        self.replacement = replacement
        self.type = type
        self.reason = reason
        self.severity = severity
        self.confidence = confidence
        self.alternatives = alternatives
        self.needsReview = needsReview
    }
}

extension SuggestedFix {
    /// The items of a reply; nil when it isn't a JSON object.
    public static func parse(_ raw: String) -> [SuggestedFix]? { LLMJSON.object(raw).map(items) }

    /// The items of `"fixes"`. An item missing its quote or replacement is left out.
    public static func items(_ json: [String: Any]) -> [SuggestedFix] {
        (json["fixes"] as? [[String: Any]] ?? []).compactMap { f in
            guard let o = f["original"] as? String, let r = f["replacement"] as? String else { return nil }
            return SuggestedFix(original: o, replacement: r, type: (f["type"] as? String ?? "").lowercased(),
                                reason: (f["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                severity: (f["severity"] as? String).flatMap { FixSeverity(rawValue: $0.lowercased()) },
                                confidence: LLMJSON.number(f["confidence"]),
                                alternatives: Array(LLMJSON.strings(f["alternatives"]).filter { $0 != r }.prefix(2)),
                                needsReview: LLMJSON.boolean(f["needs_review"]))
        }
    }
}

/// Turns quoted suggestions into verified edits.
public enum SuggestionLocator {
    /// The edits of `items` in `text`, in reading order: each quote occurs exactly once, the change passes
    /// `SuggestionValidator` (not empty or runaway, nothing in `protected` touched, no Chinese added; a translation
    /// replaces Chinese with none), and no two overlap (the first wins). Quotes are matched as written, then with
    /// curly quotes folded, which models often write straight. An item with no `category` is dropped.
    public static func locate<Item>(_ items: [Item], in text: String, protected: [NSRange], protectedWords: [String],
                                    quote: (Item) -> (original: String, replacement: String),
                                    category: (Item) -> FixCategory?) -> [(item: Item, edit: Edit)] {
        let ns = text as NSString
        var out: [(item: Item, edit: Edit)] = []
        for item in items {
            let q = quote(item)
            guard let category = category(item), let range = QuoteLocator.uniqueRange(of: q.original, in: ns) else { continue }
            let candidate = Edit(range: range, original: ns.substring(with: range), replacement: q.replacement)
            guard let verified = SuggestionValidator.validate(candidate, category: category, in: text, protected: protected,
                                                              protectedWords: protectedWords).edit,
                  !out.contains(where: { $0.edit.overlaps(verified) }) else { continue }
            out.append((item, verified))
        }
        return out.sorted { $0.edit.range.location < $1.edit.range.location }
    }

    /// The model's reason, cut to one line's worth, or `fallback` when it gave none.
    public static func reason(_ reason: String, fallback: String) -> String {
        reason.isEmpty ? fallback : String(reason.prefix(160))
    }
}
