import Foundation

extension JSONCompleting {
    /// One JSON-object completion, with one retry for a blank or malformed reply. A truncated reply isn't retried:
    /// repeating the same output cap only burns quota. Nil when no usable reply came back. Returns the reply's text
    /// (`Sendable`), checked with `LLMJSON.object`, because `[String: Any]` can't cross an `async` boundary.
    public func completeJSON(user: String, system: String, maxTokens: Int, outputLimit: Int) async throws -> String? {
        for _ in 0..<2 {
            let reply = try await complete(user: user, system: system, json: true, maxTokens: maxTokens,
                                           outputLimit: outputLimit)
            if reply.truncated { return nil }
            if LLMJSON.object(reply.text) != nil { return reply.text }
        }
        return nil
    }
}
