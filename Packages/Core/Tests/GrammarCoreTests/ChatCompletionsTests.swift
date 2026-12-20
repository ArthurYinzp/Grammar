import Foundation
import Testing
@testable import GrammarCore

@Suite struct DeepSeekCatalogTests {
    @Test func providerAndModels() {
        #expect(CloudCatalog.recommended(for: .deepSeek).id == "deepseek-flash")
        #expect(CloudCatalog.models(for: .deepSeek).map(\.id) == ["deepseek-flash", "deepseek-v4-pro"])
        #expect(CloudProvider.allCases == [.deepSeek] && CloudProvider.deepSeek.retainsData)
        #expect(CloudClient.make(model: CloudCatalog.recommended(for: .deepSeek), apiKey: "k") is ChatCompletionsClient)
    }

    @Test func keyShapes() {
        #expect(CloudProvider.deepSeek.keyProblem("sk-0123abcd") == nil)
        #expect(CloudProvider.deepSeek.keyProblem("sk-or-v1-abc") != nil)
        #expect(CloudProvider.deepSeek.keyProblem("sk-proj-abc") != nil)
        #expect(CloudProvider.deepSeek.keyProblem("abc") != nil)
    }
}

@Suite struct ChatCompletionsRequestTests {
    @Test func bodyTurnsThinkingOff() throws {
        let client = ChatCompletionsClient(model: CloudCatalog.recommended(for: .deepSeek), apiKey: "sk-test")
        let body = client.body(user: Prompt.user("He go home."), system: Prompt.system, maxTokens: 50)
        #expect(body["model"] as? String == "deepseek-flash")
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(body["reasoning_effort"] == nil)
        #expect(body["temperature"] as? Int == 0)
        #expect(body["stream"] as? Bool == true)
        #expect(body["response_format"] == nil)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.first?["role"] == "system" && messages.first?["content"] == Prompt.system)
        let req = try client.request(user: "x", system: "s", maxTokens: 10)
        #expect(req.url?.absoluteString == "https://api.deepseek.com/chat/completions")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let json = client.body(user: "x", system: "s", json: true, maxTokens: 10)
        #expect((json["response_format"] as? [String: String])?["type"] == "json_object")
    }

    @Test func customModelSendsNoThinkingSettings() {
        let body = ChatCompletionsClient(model: .custom("deepseek-x", provider: .deepSeek), apiKey: "k")
            .body(user: "x", system: "s", maxTokens: 10)
        #expect(body["thinking"] == nil && body["temperature"] == nil)
    }
}

@Suite struct ChatCompletionsStreamTests {
    private func run(_ lines: [String], limit: Int = .max) throws -> ChatCompletionsStream {
        var s = ChatCompletionsStream(outputLimit: limit)
        for l in lines { try s.feed(l) }
        return s
    }

    @Test func collectsContentUntilStop() throws {
        let s = try run([
            #"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#,
            "",
            #"data: {"choices":[{"index":0,"delta":{"content":"He goes"},"finish_reason":null}]}"#,
            ": keep-alive",
            #"data: {"choices":[{"index":0,"delta":{"reasoning_content":"hmm","content":" home."},"finish_reason":null}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":""},"finish_reason":"stop"}],"usage":{"total_tokens":9}}"#,
            "data: [DONE]",
        ])
        #expect(s.reply.text == "He goes home." && !s.reply.truncated)
    }

    @Test func anythingButStopIsCutOff() throws {
        #expect(try run([#"data: {"choices":[{"delta":{"content":"He"},"finish_reason":null}]}"#]).reply.truncated)
        #expect(try run([#"data: {"choices":[{"delta":{"content":"He"},"finish_reason":"length"}]}"#]).reply.truncated)
        #expect(try run([#"data: {"choices":[{"delta":{"content":"He"},"finish_reason":"content_filter"}]}"#]).reply.truncated)
        #expect(try run(["data: [DONE]"]).reply.truncated)
        let long = try run([#"data: {"choices":[{"delta":{"content":"abcdef"},"finish_reason":null}]}"#,
                            #"data: {"choices":[{"delta":{"content":""},"finish_reason":"stop"}]}"#], limit: 3)
        #expect(long.isFinished && long.reply.truncated)
    }

    @Test func errorsThrow() {
        #expect(throws: LLMClient.Failure.self) {
            try run([#"data: {"error":{"message":"Insufficient Balance"}}"#])
        }
    }
}

@Suite struct DeepSeekBalanceTests {
    @Test func parsesTheBalanceReply() throws {
        let body = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"},{"currency":"USD","total_balance":"2.5","granted_balance":"0","topped_up_balance":"2.5"}]}"#
        let b = try #require(DeepSeekBalance.parse(Data(body.utf8)))
        #expect(b.isAvailable)
        #expect(b.entries.count == 2)
        #expect(b.entries[0].total == Decimal(string: "110.00"))
        #expect(b.entries[0].granted == 10)
        #expect(b.display == "¥110.00 · $2.50")
    }

    @Test func emptyOrForeignReplies() {
        #expect(DeepSeekBalance.parse(Data("{}".utf8)) == nil)
        #expect(DeepSeekBalance.parse(Data("not json".utf8)) == nil)
        let empty = DeepSeekBalance.parse(Data(#"{"is_available":false,"balance_infos":[]}"#.utf8))
        #expect(empty?.isAvailable == false && empty?.display == "0")
    }

    @Test func requestShape() {
        let r = DeepSeekBalance.request(apiKey: "sk-x")
        #expect(r.url?.absoluteString == "https://api.deepseek.com/user/balance")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer sk-x")
        #expect(r.httpMethod == "GET")
    }
}
