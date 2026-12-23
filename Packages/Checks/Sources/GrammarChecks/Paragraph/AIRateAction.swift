import GrammarCore

/// How machine-written the paragraph reads (`AIJudgeCheck`), and the paragraph with the flagged sentences in plainer
/// words. An estimate, not proof.
public struct AIRateAction: ParagraphAction {
    public init() {}
    public var id: String { "ai-rate" }
    public var title: String { String(localized: "AI rate") }
    public var symbol: String { "waveform.badge.magnifyingglass" }
    public var group: ParagraphActionGroup { .check }

    public func unavailable(for paragraph: String) -> String? {
        AIRateScale.isLongEnough(paragraph) ? nil : AIRateScale.tooShort
    }

    public func run(_ paragraph: String, context: CheckContext, client: any JSONCompleting) async throws -> ParagraphActionResult {
        guard AIRateScale.isLongEnough(paragraph) else { throw ParagraphActionError.tooShort }
        let out = try await output(of: AIJudgeCheck(client: client), on: paragraph, context: context)
        guard let insight = out.insights.first else { throw ParagraphActionError.unreadable }
        let plainer = Diff.apply(out.findings.map(\.edit), to: paragraph)
        return ParagraphActionResult(insight: insight, versions: ParagraphVersions.usable([plainer], for: paragraph,
                                                                                           context: context.advancedContext))
    }
}
