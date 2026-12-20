import Foundation
import GrammarCore

/// Shared by every LLM check: the JSON object in a reply (a code fence around it is fine), the span items in it
/// (`"fixes": [{original, replacement, type, reason}]`, the shape `AdvancedReply` reads), and the locator that turns
/// a quote into a verified range (`AdvancedCheck.uniqueRange`: the quote occurs exactly once, curly quotes folded).
public enum LLMJSON {
    public static func object(_ raw: String) -> [String: Any]? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            s = String(s.drop { $0 != "\n" }.dropFirst())
            if let end = s.range(of: "```", options: .backwards) { s = String(s[..<end.lowerBound]) }
        }
        guard let start = s.firstIndex(of: "{"), let end = s.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(s[start...end].utf8)) as? [String: Any]
    }

    public static func strings(_ any: Any?) -> [String] {
        (any as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s.trimmingCharacters(in: CharacterSet(charactersIn: " %"))) }
        return nil
    }

    public static func boolean(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
        return false
    }
}

public struct SpanItem: Equatable, Sendable {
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

public enum SpanReply {
    /// The items of `"fixes"`; nil when the reply isn't a JSON object. An item missing a field is left out.
    public static func parse(_ raw: String) -> [SpanItem]? {
        guard let json = LLMJSON.object(raw) else { return nil }
        return items(json)
    }

    public static func items(_ json: [String: Any]) -> [SpanItem] {
        (json["fixes"] as? [[String: Any]] ?? []).compactMap { f in
            guard let o = f["original"] as? String, let r = f["replacement"] as? String else { return nil }
            let alternatives = LLMJSON.strings(f["alternatives"]).filter { $0 != r }.prefix(2)
            return SpanItem(original: o, replacement: r, type: (f["type"] as? String ?? "").lowercased(),
                            reason: (f["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                            severity: (f["severity"] as? String).flatMap { FixSeverity(rawValue: $0.lowercased()) },
                            confidence: LLMJSON.number(f["confidence"]),
                            alternatives: Array(alternatives), needsReview: LLMJSON.boolean(f["needs_review"]))
        }
    }
}

public enum SpanLocator {
    /// Items as findings in `text`: each quote found exactly once, the change not empty or runaway, nothing protected
    /// touched, no Chinese added (a translation must replace Chinese with no Chinese), no two overlapping (first wins).
    /// `route` maps an item's type to its check and category; items of another type are dropped.
    public static func locate(_ items: [SpanItem], in text: String, protected: [NSRange] = [],
                              protectedWords: [String] = [],
                              route: (String) -> (check: CheckID, category: FixCategory, defaultReason: String)?) -> [Finding] {
        let ns = text as NSString
        var out: [Finding] = []
        for item in items {
            guard let target = route(item.type) else { continue }
            let original = item.original
            guard let range = AdvancedCheck.uniqueRange(of: original, in: ns) else { continue }
            let quoted = ns.substring(with: range)
            let candidate = Edit(range: range, original: quoted, replacement: item.replacement)
            let validation = SuggestionValidator.validate(candidate, category: target.category, in: text,
                                                           protected: protected, protectedWords: protectedWords)
            guard let verified = validation.edit else { continue }
            if out.contains(where: { NSIntersectionRange($0.edit.range, range).length > 0 || $0.edit.range.location == range.location }) {
                continue
            }
            let reason = item.reason.isEmpty ? target.defaultReason : String(item.reason.prefix(160))
            let severity = item.severity ?? FixSeverity.defaultSeverity(for: target.category)
            let confidence = item.confidence ?? target.category.defaultLLMConfidence
            out.append(Finding(edit: verified, category: target.category, reason: reason, check: target.check,
                               ruleID: "span:" + item.type, severity: severity, confidence: confidence,
                               alternatives: item.alternatives,
                               canAutoApply: target.category.defaultCanAutoApply && !item.needsReview))
        }
        return out.sorted { $0.edit.range.location < $1.edit.range.location }
    }

    /// Exact quotes found once in `text`.
    public static func ranges(of quotes: [String], in text: String) -> [NSRange] {
        let ns = text as NSString
        return quotes.compactMap { AdvancedCheck.uniqueRange(of: $0, in: ns) }
    }
}
