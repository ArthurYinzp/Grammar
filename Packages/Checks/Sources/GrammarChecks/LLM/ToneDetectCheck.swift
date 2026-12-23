import Foundation
import GrammarCore

/// Tone detection: the document's main tones with weights, and sentences that read in a tone of their own.
public struct ToneDetectCheck: DocumentLLMCheck {
    public let client: any JSONCompleting
    public let provider: String
    public init(client: any JSONCompleting, provider: String = "deepseek") {
        self.client = client
        self.provider = provider
    }

    public var descriptor: CheckDescriptor { Self.descriptor(.toneDetect, provider: provider) }

    public var system: String {
        "You judge the tone of English writing. " + documentPreamble
            + "Keys: \"tones\": up to 3 objects {\"name\", \"weight\"} (weight 0 to 1) with names from: "
            + Tone.allCases.map(\.rawValue).joined(separator: ", ") + ". "
            + "\"sentences\": up to 5 objects {\"quote\" (an exact sentence from the text), \"tone\", \"note\" (at most "
            + "12 words: how a reader may take it)} for sentences whose tone stands out."
    }

    public func user(_ input: CheckInput) -> String { Prompt.user(input.text) }

    public func parse(_ json: [String: Any], input: CheckInput) -> CheckOutput {
        let labels = (json["tones"] as? [[String: Any]] ?? []).compactMap { t -> Insight.Label? in
            guard let n = t["name"] as? String, let tone = Tone(rawValue: n.lowercased()) else { return nil }
            return .init(name: tone.title, weight: min(1, max(0, LLMJSON.number(t["weight"]) ?? 0)))
        }
        let ns = input.text as NSString
        let highlights = (json["sentences"] as? [[String: Any]] ?? []).compactMap { s -> Insight.Highlight? in
            guard let q = s["quote"] as? String, let r = QuoteLocator.uniqueRange(of: q, in: ns) else { return nil }
            return .init(range: r, kind: "tone:" + (s["tone"] as? String ?? ""), note: s["note"] as? String ?? "")
        }
        return CheckOutput(insights: [Insight(check: .toneDetect, labels: labels, highlights: highlights)])
    }
}
