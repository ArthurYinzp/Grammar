import Foundation
import GrammarCore

/// The existing spelling-and-grammar pipeline (`CheckPipeline`: sentence cache, cursor-first order, post-filters)
/// as a check. It adds nothing: the pipeline's edits become findings, its covered paragraphs the output's.
public struct ProofreadCheck: Check {
    public let pipeline: CheckPipeline
    public let scope: CheckPipeline.Scope
    /// Set on the pipeline before the pass (the shared pipeline may hold another app's options).
    public let client: (any Corrector)?
    public let options: CheckOptions?
    public let engine: CheckEngine
    public let privacy: CheckPrivacy

    public init(pipeline: CheckPipeline, scope: CheckPipeline.Scope = .init(), client: (any Corrector)? = nil,
                options: CheckOptions? = nil, engine: CheckEngine = .onDevice, privacy: CheckPrivacy = .staysOnMac) {
        self.pipeline = pipeline
        self.scope = scope
        self.client = client
        self.options = options
        self.engine = engine
        self.privacy = privacy
    }

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .proofread, output: .findings, scope: .sentence, trigger: .asYouType, engine: engine,
                        privacy: privacy, priority: 0)
    }

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let r = try await pipeline.check(input.text, scope: scope, options: options, client: client)
        let findings = r.edits.map { e -> Finding in
            let c = FixClassifier.classify(e, in: input.text)
            return Finding(edit: e, category: c, reason: FixClassifier.reason(for: e, category: c, in: input.text), check: .proofread)
        }
        return CheckOutput(findings: findings, covered: r.covered, failed: r.rejectedChunks, sent: r.requests)
    }
}

/// DeepSeek's paragraph-level advanced review as a `Check`: complex grammar, long sentences, clarity, academic
/// style and translation. Its priority is below the basic pipeline, so an overlapping Apple/basic fix always
/// wins when `CheckRunner` merges both in the document panel.
public struct DeepSeekAdvancedCheck: Check {
    public let client: any JSONCompleting
    public let lanes: Int
    public let provider: String
    public let checker: AdvancedChecker?

    public init(client: any JSONCompleting, lanes: Int = 1, provider: String = "deepseek",
                checker: AdvancedChecker? = nil) {
        self.client = client
        self.lanes = max(1, lanes)
        self.provider = provider
        self.checker = checker
    }

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .dualReview, output: .findings, scope: .paragraph, trigger: .onDemand,
                        engine: .cloudLLM, privacy: .sendsTo(provider: provider), priority: -1)
    }

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let active = checker ?? AdvancedChecker(client: client, lanes: lanes)
        let result = try await active.check(
            input.text, within: input.within, protectBlocks: input.protectBlocks,
            context: input.context.advancedContext)
        let findings = result.fixes.map { fix in
            Finding(edit: fix.edit, category: fix.kind.category, reason: fix.reason, check: .dualReview,
                    ruleID: "advanced:" + fix.kind.rawValue, severity: fix.severity,
                    confidence: fix.confidence, alternatives: fix.alternatives,
                    canAutoApply: fix.canAutoApply)
        }
        return CheckOutput(findings: findings, covered: result.covered, failed: result.failed, sent: result.sent)
    }
}

/// The document panel's Overview scores that aren't one check's own.
public enum DocumentScores {
    /// 100 minus 10 points per suggestion per 100 words (spelling, grammar and the rules), at least 0.
    public static func correctness(findings: [Finding], text: String) -> Insight.Score {
        let words = max(1, Shingles.words(text).count)
        let value = max(0, 100 - Double(findings.count) / Double(words) * 1000).rounded()
        return .init(id: "correctness", name: String(localized: "Correctness"), value: value,
                     detail: String(localized: "\(findings.count) suggestion(s) in \(words) words"))
    }
}
