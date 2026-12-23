import Foundation
import GrammarCore

/// Paraphrase a selection for a tone and audience: three versions; the first is offered as a finding over the
/// whole text (the selection), the others are listed.
public struct ParaphraseCheck: DocumentLLMCheck {
    public let client: any JSONCompleting
    public let provider: String
    public init(client: any JSONCompleting, provider: String = "deepseek") {
        self.client = client
        self.provider = provider
    }

    public var descriptor: CheckDescriptor { Self.descriptor(.paraphrase, provider: provider, output: .both) }

    public var system: String {
        "You rewrite English text. " + documentPreamble
            + "Rewrite the text in the tone and for the audience named before it, keeping its meaning, facts, names, "
            + "numbers and citations. Keys: \"versions\": exactly 3 rewrites, from closest to the original to freest."
    }

    public func user(_ input: CheckInput) -> String {
        let tone = input.context.targetTone?.rawValue ?? "neutral"
        let a = input.context.audience.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Tone: \(tone)\nAudience: \(a.isEmpty ? "general" : String(a.prefix(200)))\n"
            + (input.context.level.map { $0.promptLines + "\n" } ?? "") + Prompt.user(input.text)
    }

    public func parse(_ json: [String: Any], input: CheckInput) -> CheckOutput {
        let versions = ParagraphVersions.usable(LLMJSON.strings(json["versions"]), for: input.text,
                                                context: input.context.advancedContext)
        let ns = input.text as NSString
        var findings: [Finding] = []
        if let first = versions.first, first != input.text, ns.length > 0 {
            findings.append(Finding(edit: Edit(range: NSRange(location: 0, length: ns.length), original: input.text, replacement: first),
                                    category: .rewrite, reason: String(localized: "Paraphrased."), check: .paraphrase,
                                    ruleID: "paraphrase", confidence: 0.68, canAutoApply: false))
        }
        return CheckOutput(findings: findings, insights: [Insight(check: .paraphrase, items: versions)])
    }
}
