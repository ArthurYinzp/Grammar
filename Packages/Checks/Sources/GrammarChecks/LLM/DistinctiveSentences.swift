import Foundation
import GrammarCore

/// Picks the most distinctive sentences of a text and a literature search query for each (the first step of the
/// academic similarity check in GrammarServices).
public struct DistinctiveSentences: Sendable {
    public let client: any JSONCompleting
    public init(client: any JSONCompleting) { self.client = client }

    public static let system =
        "You prepare a plagiarism search in academic literature. " + documentPreamble
            + "Pick up to 5 sentences of the text that state specific claims, definitions or findings a source may have "
            + "written first (not generic sentences). Keys: \"picks\": objects {\"quote\" (an exact sentence from the "
            + "text), \"query\" (4 to 10 keywords to find a matching paper)}."

    public struct Pick: Equatable, Sendable {
        public var range: NSRange
        public var sentence: String
        public var query: String
    }

    /// Nil when the answer can't be read.
    public func picks(_ text: String) async throws -> [Pick]? {
        guard let raw = try await client.completeJSON(user: Prompt.user(text), system: Self.system, maxTokens: 1200,
                                                      outputLimit: 12000),
              let json = LLMJSON.object(raw) else { return nil }
        return Self.parse(json, text: text)
    }

    public static func parse(_ json: [String: Any], text: String) -> [Pick] {
        let ns = text as NSString
        return (json["picks"] as? [[String: Any]] ?? []).compactMap { p in
            guard let q = p["quote"] as? String, let query = p["query"] as? String,
                  let r = QuoteLocator.uniqueRange(of: q, in: ns) else { return nil }
            return Pick(range: r, sentence: ns.substring(with: r), query: String(query.prefix(200)))
        }.prefix(5).map { $0 }
    }
}
