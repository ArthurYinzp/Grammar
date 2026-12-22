import Foundation
import Testing
@testable import GrammarCore

/// The Apple backend's pure rules (PLAN.md §3 "Apple Intelligence"). The model itself needs macOS 26 and
/// Apple Intelligence; these run anywhere.
@Suite struct AppleModelTests {
    @Test func appleFirstThenDeepSeek() {
        #expect(ModelBackend.choose(apple: .available, cloudKey: false) == .apple)
        #expect(ModelBackend.choose(apple: .available, cloudKey: true) == .apple)
        for a in AppleModelAvailability.allCases where a != .available {
            #expect(ModelBackend.choose(apple: a, cloudKey: true) == .cloud)
            #expect(ModelBackend.choose(apple: a, cloudKey: false) == .unusable(a))
        }
    }

    @Test func explicitCloudChoiceKeepsDeepSeekAsBase() {
        #expect(ModelBackend.choose(apple: .available, cloudKey: true, prefersCloudBase: true) == .cloud)
        // Without a key the explicit cloud choice can't run; Apple remains usable, or the unavailable reason
        // when Apple cannot answer either.
        #expect(ModelBackend.choose(apple: .available, cloudKey: false, prefersCloudBase: true) == .apple)
        #expect(ModelBackend.choose(apple: .notEnabled, cloudKey: false, prefersCloudBase: true)
            == .unusable(.notEnabled))
    }

    @Test func advancedReviewRunsWheneverDeepSeekIsAvailable() {
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: true, hasDeepSeek: false) == .off)
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: false, hasDeepSeek: true) == .off)
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: true, hasDeepSeek: true) == .cloud)
        // With Apple available: Apple is the basic checker, DeepSeek is the advanced reviewer.
        #expect(ModelBackend.choose(apple: .available, cloudKey: true) == .apple)
        // Without Apple: DeepSeek's base pipeline runs too, so basic and advanced are both preserved.
        #expect(ModelBackend.choose(apple: .osTooOld, cloudKey: true) == .cloud)
    }

    @Test func errorsThatStopTheCheck() {
        let fatal: [AppleModelError] = [.unavailable(.notEnabled), .assetsUnavailable, .rateLimited]
        let skip: [AppleModelError] = [.guardrail, .refusal, .unsupportedLanguage, .contextOverflow,
                                       .concurrentRequests, .decodingFailure, .other("x")]
        for e in fatal { #expect(e.failure.fatal, "\(e.name)") }
        for e in skip { #expect(!e.failure.fatal, "\(e.name)") }
        #expect(AppleModelError.unavailable(.notEnabled).failure.message.contains("System Settings"))
    }

    @Test func truncationRule() {
        let input = "She have two cat."
        #expect(AppleModel.maxTokens(for: input) == 2 * 17 + 64)
        #expect(!AppleModel.isTruncated(reply: "She has two cats.", input: input))
        #expect(!AppleModel.isTruncated(reply: String(repeating: "a", count: 97), input: input))
        #expect(AppleModel.isTruncated(reply: String(repeating: "a", count: 98), input: input))
    }

    @Test func unavailableBuildsSayOsTooOld() {
        // This test host may be macOS 14/15 (always osTooOld) or 26 (any value); it must never crash.
        let a = AppleModelAvailability.system()
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 { #expect(a == .osTooOld) }
    }

    @Test func fallsBackToDeepSeekWhenAppleCannotAnswer() async throws {
        struct Broken: Corrector {
            func correct(_ text: String, system: String) async throws -> LLMClient.Reply {
                throw LLMClient.Failure(message: "ModelManager not ready")
            }
        }
        struct Good: Corrector {
            func correct(_ text: String, system: String) async throws -> LLMClient.Reply {
                LLMClient.Reply(text: "I will go home tomorrow.", truncated: false)
            }
        }
        let c = FallbackCorrector(primary: Broken(), fallback: Good())
        let reply = try await c.correct("I will went home tomorrow.", system: "s")
        #expect(reply.text == "I will go home tomorrow.")
    }

    /// Run with `GRAMMAR_APPLE_LIVE=1 swift test --filter liveApple` on a Mac with Apple Intelligence on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GRAMMAR_APPLE_LIVE"] == "1"))
    func liveAppleFixesModalPastTense() async throws {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else { return }
        guard AppleModelAvailability.system().isAvailable else { return }
        let reply = try await AppleModelClient().correct("I will went home tomorrow", system: Prompt.system)
        #expect(reply.text.contains("I will go home tomorrow"))

        let text = "I will went home tomorrow"
        let checked = try await CheckPipeline(client: AppleModelClient()).check(text)
        #expect(Diff.apply(checked.edits, to: text) == "I will go home tomorrow")
        #endif
    }

    /// Run with `GRAMMAR_APPLE_LIVE=1`: Apple's basic prompt must leave a clear but long sentence for DeepSeek.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GRAMMAR_APPLE_LIVE"] == "1"))
    func liveAppleLeavesLongSentenceForDeepSeek() async throws {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else { return }
        guard AppleModelAvailability.system().isAvailable else { return }
        let text = "Although the committee had reviewed the plans carefully over several weeks, it still needed "
            + "to discuss several important issues about funding, staffing, accessibility, and the final schedule "
            + "before it could make a decision that everyone could support."
        let reply = try await AppleModelClient().correct(text, system: Prompt.system)
        #expect(reply.text.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                "Apple should leave complex sentence-level rewriting to DeepSeek")
        #endif
    }

    /// Run with `GRAMMAR_APPLE_LIVE=1`: dangling modifiers and clause-level restructuring belong to DeepSeek.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GRAMMAR_APPLE_LIVE"] == "1"))
    func liveAppleLeavesComplexGrammarForDeepSeek() async throws {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *) else { return }
        guard AppleModelAvailability.system().isAvailable else { return }
        let text = "Having completed the interviews carefully, the findings were summarized by the research team."
        let reply = try await AppleModelClient().correct(text, system: Prompt.system)
        #expect(reply.text.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                "Apple should leave dangling-modifier and sentence-level grammar fixes to DeepSeek")
        #endif
    }

    /// A refusal leaves the paragraph unchanged (counted as rejected); a lost model stops the check.
    @Test func pipelineSkipsRefusalsAndStopsOnFatal() async throws {
        struct Throwing: Corrector {
            let error: AppleModelError
            func correct(_ text: String, system: String) async throws -> LLMClient.Reply { throw error.failure }
        }
        let refused = ProofreadEngine(client: Throwing(error: .guardrail), options: CheckOptions())
        let r = try await refused.check("She have two cat.")
        #expect(r.edits.isEmpty)
        #expect(r.rejectedChunks == 1)

        let gone = ProofreadEngine(client: Throwing(error: .unavailable(.notEnabled)), options: CheckOptions())
        await #expect(throws: LLMClient.Failure.self) { _ = try await gone.check("She have two cat.") }
    }
}
