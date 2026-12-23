import Foundation
import Testing
import GrammarCore
@testable import GrammarChecks

/// Replies in the order they are given; the last one repeats.
private actor ScriptedClient: JSONCompleting {
    private let replies: [ModelReply]
    private(set) var calls = 0

    init(_ replies: [ModelReply]) { self.replies = replies }

    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
        defer { calls += 1 }
        return replies[min(calls, replies.count - 1)]
    }
}

/// The dual review, the composed span checks and the document checks treat a model's reply the same way: one retry for
/// a reply that isn't JSON, none for one that was cut off, and only quotes that name one place in the text.
@Suite struct ModelReplyHandlingTests {
    static let text = "The results was good and we will utilize the method in the next study of the river."
    static let blank = ModelReply(text: "", truncated: false)
    static let cut = ModelReply(text: #"{"fixes":[]}"#, truncated: true)

    static func fixes(_ items: [[String: Any]]) -> ModelReply {
        let data = try! JSONSerialization.data(withJSONObject: ["fixes": items, "takeaways": ["It went well."]])
        return ModelReply(text: String(decoding: data, as: UTF8.self), truncated: false)
    }

    private func outcomes(_ replies: [ModelReply]) async throws -> [(failed: Int, sent: Int, calls: Int)] {
        let input = CheckInput(text: Self.text)
        let a = ScriptedClient(replies), b = ScriptedClient(replies), c = ScriptedClient(replies)
        let review = try await AdvancedChecker(client: a).check(Self.text)
        let spans = try await ReviewComposer(checks: [ClaritySpan()], client: b).run(input)
        let document = try await ReaderReactionsCheck(client: c).run(input)
        return [(review.failed, review.sent, await a.calls), (spans.failed, spans.sent, await b.calls),
                (document.failed, document.sent, await c.calls)]
    }

    @Test func aBlankReplyIsAskedForOnceMore() async throws {
        for o in try await outcomes([Self.blank, Self.fixes([])]) {
            #expect(o.failed == 0 && o.sent == 1 && o.calls == 2)
        }
        for o in try await outcomes([Self.blank]) { #expect(o.failed == 1 && o.sent == 1 && o.calls == 2) }
    }

    @Test func aCutOffReplyIsNotRetried() async throws {
        for o in try await outcomes([Self.cut]) { #expect(o.failed == 1 && o.sent == 1 && o.calls == 1) }
    }

    @Test func bothReviewsLocateTheSameFixes() async throws {
        let long = String(repeating: "r", count: 200)
        let reply = Self.fixes([
            ["original": "will utilize the method", "replacement": "will use the method", "type": "clarity", "reason": long,
             "severity": "error", "confidence": "0.4", "alternatives": ["will use the method", "use it", " ", "apply it", "x"]],
            ["original": "utilize", "replacement": "use", "type": "clarity", "reason": "overlaps the first"],
            ["original": "the", "replacement": "a", "type": "clarity", "reason": "more than one place"],
            ["original": "was good", "replacement": "went well", "type": "Clarity", "needs_review": "yes"],
            ["original": "The results", "replacement": "Findings", "type": "unknown"],
            ["original": "next study", "type": "clarity"],
        ])
        let review = try await AdvancedChecker(client: ScriptedClient([reply])).check(Self.text).fixes
        let spans = try await ReviewComposer(checks: [ClaritySpan()], client: ScriptedClient([reply]))
            .run(CheckInput(text: Self.text)).findings
        #expect(review.map(\.edit.original) == ["was good", "will utilize the method"])
        #expect(review.map(\.edit) == spans.map(\.edit))
        #expect(review.map(\.reason) == ["Clearer wording.", String(long.prefix(160))])
        #expect(spans.map(\.reason) == review.map(\.reason))
        #expect(review.map(\.severity) == [.suggestion, .error] && spans.map(\.severity) == [.suggestion, .error])
        #expect(review.map(\.confidence)[1] == 0.4 && spans.map(\.confidence)[1] == 0.4)
        #expect(review.map(\.alternatives) == [[], ["use it", "apply it"]] && spans.map(\.alternatives) == review.map(\.alternatives))
        #expect(review.allSatisfy { !$0.canAutoApply } && spans.allSatisfy { !$0.canAutoApply })
    }
}
