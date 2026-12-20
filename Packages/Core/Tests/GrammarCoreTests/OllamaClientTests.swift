import Foundation
import Testing
@testable import GrammarCore

@Suite struct OllamaClientTests {
    @Test func defaultsUseLocalhostAndDefaultModel() {
        #expect(OllamaClient.defaultBaseURLString == "http://127.0.0.1:11434")
        #expect(OllamaClient.defaultModel == "gemma4:e2b")
    }

    @Test func chatBodyIsNonStreamingAndDisablesThinking() throws {
        let client = OllamaClient(baseURL: URL(string: OllamaClient.defaultBaseURLString)!)
        let body = client.chatBody(
            messages: [["role": "user", "content": "He go home."]],
            json: false,
            maxTokens: 64
        )
        #expect(body["model"] as? String == "gemma4:e2b")
        #expect(body["think"] as? Bool == false)
        #expect(body["stream"] as? Bool == false)
        #expect(body["keep_alive"] as? String == "30m")
        #expect(body["format"] == nil)
        #expect((body["options"] as? [String: Any])?["num_predict"] as? Int == 64)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.first?["content"] == "He go home.")
    }

    @Test func jsonCompletionUsesOllamaJsonFormat() {
        let client = OllamaClient(baseURL: URL(string: OllamaClient.defaultBaseURLString)!)
        let body = client.chatBody(messages: [], json: true, maxTokens: 20)
        #expect(body["format"] as? String == "json")
    }

    @Test func modelBackendPrefersOllamaWhenEnabled() {
        #expect(ModelBackend.choose(apple: .available, cloudKey: true, ollamaEnabled: true) == .ollama)
        #expect(ModelBackend.choose(apple: .available, cloudKey: true) == .apple)
    }

    @Test func loadedModelMatchingRespectsTagBoundaries() {
        #expect(OllamaClient.matchesLoadedModel(candidate: "gemma4:e2b", target: "gemma4:e2b"))
        #expect(OllamaClient.matchesLoadedModel(candidate: "gemma4:latest", target: "gemma4"))
        #expect(OllamaClient.matchesLoadedModel(candidate: "gemma4", target: "gemma4:latest"))
        #expect(!OllamaClient.matchesLoadedModel(candidate: "", target: "gemma4:e2b"))
        #expect(!OllamaClient.matchesLoadedModel(candidate: "gemma4", target: "gemma4:e2b"))
        #expect(!OllamaClient.matchesLoadedModel(candidate: "gemma4:e2b", target: "gemma4:26b"))
        #expect(!OllamaClient.matchesLoadedModel(candidate: "gemma4:e2b-q4", target: "gemma4:e2b"))
    }

    @Test func loopbackDetectionDistinguishesLocalFromRemoteTailscale() {
        #expect(OllamaClient.isLoopback(URL(string: "http://127.0.0.1:11434")!))
        #expect(OllamaClient.isLoopback(URL(string: "http://localhost:11434")!))
        #expect(OllamaClient.isLoopback(URL(string: "http://[::1]:11434")!))
        #expect(!OllamaClient.isLoopback(URL(string: "http://100.64.1.2:11434")!))
        #expect(!OllamaClient.isLoopback(URL(string: "http://gpu-box.tailnet.ts.net:11434")!))
    }

    @Test func retriesTransientServerFailureAndBlankJSON() async throws {
        final class StubProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                do {
                    guard let (resp, data) = try Self.handler?(request) else { return }
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: cfg)
        var calls = 0
        StubProtocol.handler = { req in
            calls += 1
            let url = req.url!
            if calls == 1 {
                let r = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (r, Data(#"{"error":"busy"}"#.utf8))
            }
            if calls == 2 {
                let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (r, Data(#"{"message":{"content":"   "},"done":true,"done_reason":"stop"}"#.utf8))
            }
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (r, Data(#"{"message":{"content":"{\"ok\":true}"},"done":true,"done_reason":"stop"}"#.utf8))
        }
        defer { StubProtocol.handler = nil }

        let client = OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            session: session,
            maxRetries: 2,
            retryBaseDelay: 0,
            sleeper: { _ in }
        )
        let reply = try await client.complete(user: "hi", system: "sys", json: true, maxTokens: 32)
        #expect(calls == 3)
        #expect(reply.text == #"{"ok":true}"#)
        #expect(!reply.truncated)
    }
}
