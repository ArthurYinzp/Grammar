import Foundation
import GrammarCore

/// Reader reactions: what a reader takes away, what they would ask, and where they get lost.
public struct ReaderReactionsCheck: DocumentLLMCheck {
    public let client: any JSONCompleting
    public let provider: String
    public init(client: any JSONCompleting, provider: String = "deepseek") {
        self.client = client
        self.provider = provider
    }

    public var descriptor: CheckDescriptor { Self.descriptor(.readerReactions, provider: provider) }

    public var system: String {
        "You are a careful first-time reader of the document. " + documentPreamble
            + "Keys: \"takeaways\": up to 3 sentences, what a reader remembers. \"questions\": up to 3 questions the "
            + "reader is left with. \"confusions\": up to 3 objects {\"quote\" (an exact quote from the text), \"note\" "
            + "(why it is confusing, at most 15 words)}. Read as the audience named before the text, if any."
    }

    public func user(_ input: CheckInput) -> String {
        let a = input.context.audience.trimmingCharacters(in: .whitespacesAndNewlines)
        return (a.isEmpty ? "" : "Audience: \(a.prefix(200))\n") + Prompt.user(input.text)
    }

    public func parse(_ json: [String: Any], input: CheckInput) -> CheckOutput {
        let ns = input.text as NSString
        let confusions = (json["confusions"] as? [[String: Any]] ?? []).compactMap { c -> Insight.Highlight? in
            guard let q = c["quote"] as? String, let r = QuoteLocator.uniqueRange(of: q, in: ns) else { return nil }
            return .init(range: r, kind: "confusion", note: c["note"] as? String ?? "")
        }
        let items = LLMJSON.strings(json["takeaways"]).map { "Takeaway: " + $0 }
            + LLMJSON.strings(json["questions"]).map { "Question: " + $0 }
        return CheckOutput(insights: [Insight(check: .readerReactions, highlights: confusions, items: items)])
    }
}
