import Foundation

/// Shared JSON reply parser for all LLM checks (`AdvancedReply`, `SpanReply`, `DocumentChecks`, `ParagraphAction`):
/// tolerates surrounding prose or fenced code blocks and coerces numeric/boolean/string-array fields safely.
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
        (any as? [Any] ?? [])
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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
