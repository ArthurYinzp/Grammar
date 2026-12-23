import Foundation

/// Minimal OpenAI-compatible chat client for local benchmark servers and tests.
public struct LLMClient: Corrector {
    public var baseURL: URL
    public var model: String
    public var timeout: TimeInterval

    public init(baseURL: URL, model: String = "local", timeout: TimeInterval = 60) {
        self.baseURL = baseURL
        self.model = model
        self.timeout = timeout
    }

    /// Output cap: one token per input UTF-16 unit plus slack. Dense scripts (CJK, Cyrillic, code)
    /// can need about that many; normal English needs ~1/4. Truncated replies are rejected anyway.
    public static func maxTokens(for text: String) -> Int { text.utf16.count + 64 }

    /// Returns the model's raw corrected text for `text`. `system` must be the session's fixed prompt
    /// (`Prompt.system(for:)`), the same string for every request, so the server's prompt cache holds.
    public func correct(_ text: String, system: String = Prompt.system) async throws -> ModelReply {
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": Prompt.user(text)],
            ],
            "temperature": 0,
            "seed": 1,
            "max_tokens": Self.maxTokens(for: text),
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw ModelFailure(message: String(localized: "Model server returned HTTP \(code): \(String(decoding: data.prefix(300), as: UTF8.self))"))
        }
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let choice = choices.first,
            let message = choice["message"] as? [String: Any],
            let content = message["content"] as? String
        else { throw ModelFailure(message: String(localized: "Unexpected response from model server")) }
        let finish = choice["finish_reason"] as? String
        return ModelReply(text: content, truncated: finish == "length")
    }
}
