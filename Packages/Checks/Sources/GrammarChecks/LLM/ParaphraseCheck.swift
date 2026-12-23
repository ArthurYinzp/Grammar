import Foundation
import GrammarCore

/// Paraphrase a selection for a tone and audience: three versions; the first is offered as a finding over the
/// whole text (the selection), the others are listed.
public struct ParaphraseCheck: DocumentLLMCheck {
    public let client: any JSONCompleting
    public let provider: String
    /// Word levels, for the writer's own level; nil: only the prompt holds the level.
    let levels: WordLevels?
    /// Whether the system's spelling checker knows a word; nil: not checked.
    let isWord: (@Sendable (String) async -> Bool)?

    public init(client: any JSONCompleting, provider: String = "deepseek", levels: WordLevels? = nil,
                isWord: (@Sendable (String) async -> Bool)? = nil) {
        self.client = client
        self.provider = provider
        self.levels = levels
        self.isWord = isWord
    }

    public var descriptor: CheckDescriptor { Self.descriptor(.paraphrase, provider: provider, output: .both) }

    public var system: String {
        "You rewrite English text. " + documentPreamble
            + "Rewrite the text in the tone and for the audience named before it, keeping its meaning, facts, names, "
            + "numbers and citations. Keys: \"versions\": exactly 3 rewrites, from closest to the original to freest."
    }

    /// Asks once more when a version has words above the writer's level or no words at all (`RewriteVocabulary`).
    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let length = input.text.utf16.count
        guard input.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 else { return CheckOutput() }
        var sent = 0
        let best = try await RewriteVocabulary.versions(of: input.text, context: input.context, levels: levels, isWord: isWord) { extra in
            sent += 1
            guard let raw = try await client.completeJSON(user: user(input, extra: extra), system: system,
                                                          maxTokens: min(8192, length + 1500), outputLimit: length * 4 + 8000),
                  let json = LLMJSON.object(raw) else { throw RewriteError.unreadable }
            return usable(json, for: input)
        }
        guard !best.isEmpty else { throw RewriteError.noVersion }
        var out = output(best.map(\.text), for: input)
        out.sent = sent
        return out
    }

    public func user(_ input: CheckInput) -> String { user(input, extra: "") }

    private func user(_ input: CheckInput, extra: String) -> String {
        let tone = input.context.targetTone?.rawValue ?? "neutral"
        let a = input.context.audience.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Tone: \(tone)\nAudience: \(a.isEmpty ? "general" : String(a.prefix(200)))\n"
            + (input.context.level.map { $0.promptLines + "\n" } ?? "") + extra + Prompt.user(input.text)
    }

    public func parse(_ json: [String: Any], input: CheckInput) -> CheckOutput {
        output(usable(json, for: input), for: input)
    }

    private func usable(_ json: [String: Any], for input: CheckInput) -> [String] {
        ParagraphVersions.usable(LLMJSON.strings(json["versions"]), for: input.text, context: input.context.advancedContext)
    }

    private func output(_ versions: [String], for input: CheckInput) -> CheckOutput {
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
