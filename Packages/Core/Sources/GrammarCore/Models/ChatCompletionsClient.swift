import Foundation

/// BYOK cloud client for providers that speak only the OpenAI Chat Completions API (DeepSeek):
/// `POST {base}/chat/completions` with SSE streaming. The session's fixed
/// system prompt is the first message (byte-identical per request, so the provider's prefix cache holds), the
/// paragraph the user message, and the raw reply goes through the same post-filters.
///
/// Thinking is turned off with `thinking.type` "disabled" when the model's `reasoningEffort` is "none".
/// A reply counts as complete only when the stream ends with `finish_reason` "stop".
public struct ChatCompletionsClient: Corrector {
    public var model: CloudModel
    public var apiKey: String
    /// Idle timeout between streamed bytes.
    public var timeout: TimeInterval
    public var session: URLSession
    /// Extra attempts for transient failures (429, 408, 5xx, lost connection, blank JSON).
    public var maxRetries: Int
    public var retryBaseDelay: TimeInterval
    public var sleeper: @Sendable (TimeInterval) async throws -> Void

    public init(model: CloudModel, apiKey: String, timeout: TimeInterval = 30, session: URLSession = .shared,
                maxRetries: Int = 2, retryBaseDelay: TimeInterval = 0.5,
                sleeper: @escaping @Sendable (TimeInterval) async throws -> Void = { delay in
                    if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                }) {
        self.model = model
        self.apiKey = apiKey
        self.timeout = timeout
        self.session = session
        self.maxRetries = max(0, maxRetries)
        self.retryBaseDelay = max(0, retryBaseDelay)
        self.sleeper = sleeper
    }

    public var provider: CloudProvider { model.provider }

    /// Proofreading output cap (UTF-16): a reply past it is a rewrite or a runaway, never applied.
    public static func outputLimit(for text: String) -> Int { text.utf16.count * 2 + 200 }

    /// A non-200 reply as a message for the user. Authentication/billing/unknown-model/request-shape failures are
    /// fatal; 408, 429 and 5xx are transient and retryable.
    static func failure(status: Int, body: Data, provider: CloudProvider) -> LLMClient.Failure {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let detail = ((json?["error"] as? [String: Any])?["message"] as? String)
            ?? String(decoding: body.prefix(200), as: UTF8.self)
        let head: String
        switch status {
        case 401: head = String(localized: "\(provider.name) rejected the API key")
        case 402: head = String(localized: "\(provider.name): not enough credits")
        case 403: head = String(localized: "\(provider.name) refused the request")
        case 404: head = String(localized: "\(provider.name) can't serve this model")
        case 429: head = String(localized: "\(provider.name) rate limit or quota reached")
        default: head = String(localized: "\(provider.name) returned HTTP \(status)")
        }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = trimmed.isEmpty ? head : "\(head): \(trimmed.prefix(200))"
        let retryable = status == 408 || status == 429 || status >= 500
        let fatal = (400..<500).contains(status) && !retryable
        return LLMClient.Failure(message: message, fatal: fatal, retryable: retryable)
    }

    /// Exponential backoff capped at 8 seconds. Kept pure so retry behavior is unit-testable without sleeping.
    public static func retryDelay(attempt: Int, base: TimeInterval) -> TimeInterval {
        min(8, max(0, base) * pow(2, Double(max(0, attempt))))
    }

    static func isTransient(_ error: Error) -> Bool {
        if let failure = error as? LLMClient.Failure { return failure.retryable }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed,
                 .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// The JSON body for one request. `json`: ask for a JSON object (`response_format`); the prompt must say
    /// so too. `maxTokens`: the output cap, by default the proofreading one (`LLMClient.maxTokens`).
    public func body(user: String, system: String, json: Bool = false, maxTokens: Int) -> [String: Any] {
        var b: [String: Any] = [
            "model": model.id,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "max_tokens": maxTokens,
            "stream": true,
        ]
        if model.supportsTemperature { b["temperature"] = 0 }
        if let effort = model.reasoningEffort {
            b["thinking"] = ["type": effort == "none" ? "disabled" : "enabled"]
            if effort != "none" { b["reasoning_effort"] = effort }
        }
        if json { b["response_format"] = ["type": "json_object"] }
        return b
    }

    public func request(user: String, system: String, json: Bool = false, maxTokens: Int) throws -> URLRequest {
        var req = URLRequest(url: provider.baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body(user: user, system: system, json: json,
                                                                       maxTokens: maxTokens))
        return req
    }

    public func correct(_ text: String, system: String) async throws -> LLMClient.Reply {
        try await complete(user: Prompt.user(text), system: system, maxTokens: LLMClient.maxTokens(for: text),
                           outputLimit: Self.outputLimit(for: text))
    }

    /// One streamed completion. `outputLimit` (UTF-16): stop reading past it, and the reply counts as cut off.
    public func complete(user: String, system: String, json: Bool = false, maxTokens: Int,
                         outputLimit: Int = .max) async throws -> LLMClient.Reply {
        var attempt = 0
        while true {
            do {
                let reply = try await completeOnce(user: user, system: system, json: json,
                                                   maxTokens: maxTokens, outputLimit: outputLimit)
                // Some providers replace malformed JSON with spaces and still report finish_reason=stop.
                let blankJSON = json && reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if blankJSON, attempt < maxRetries {
                    try await sleeper(Self.retryDelay(attempt: attempt, base: retryBaseDelay))
                    attempt += 1
                    continue
                }
                return reply
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard Self.isTransient(error), attempt < maxRetries else { throw error }
                try await sleeper(Self.retryDelay(attempt: attempt, base: retryBaseDelay))
                attempt += 1
            }
        }
    }

    private func completeOnce(user: String, system: String, json: Bool, maxTokens: Int,
                              outputLimit: Int) async throws -> LLMClient.Reply {
        let (bytes, resp) = try await session.bytes(for: request(user: user, system: system, json: json,
                                                                 maxTokens: maxTokens))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            var data = Data()
            for try await b in bytes {
                data.append(b)
                if data.count >= 4096 { break }
            }
            throw Self.failure(status: status, body: data, provider: provider)
        }
        var stream = ChatCompletionsStream(outputLimit: outputLimit)
        for try await line in bytes.lines {
            try stream.feed(line)
            if stream.isFinished { break }
        }
        return stream.reply
    }
}

/// Reads a Chat Completions event stream line by line (`data: {json}` chunks, then `data: [DONE]`). Collects
/// `delta.content` (never `reasoning_content`) and notes how the reply ended: anything but `finish_reason`
/// "stop" counts as cut off, so a dropped connection, a length stop or a content filter is never applied.
public struct ChatCompletionsStream: Sendable {
    public private(set) var text = ""
    public private(set) var isFinished = false
    public private(set) var finishReason: String?
    let outputLimit: Int

    public init(outputLimit: Int = .max) {
        self.outputLimit = outputLimit
    }

    public var reply: LLMClient.Reply { LLMClient.Reply(text: text, truncated: finishReason != "stop") }

    public mutating func feed(_ line: String) throws {
        guard !isFinished, line.hasPrefix("data:") else { return }  // `:` keep-alive comments, blank lines
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            isFinished = true
            return
        }
        guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
        if let error = event["error"] as? [String: Any] {
            throw LLMClient.Failure(message: String(localized: "The model failed: \(error["message"] as? String ?? String(localized: "no reason given"))"))
        }
        guard let choice = (event["choices"] as? [[String: Any]])?.first else { return }
        if let delta = choice["delta"] as? [String: Any], let piece = delta["content"] as? String {
            text += piece
            if text.utf16.count > outputLimit {
                finishReason = "limit"  // not "stop": rejected
                isFinished = true
                return
            }
        }
        if let reason = choice["finish_reason"] as? String {
            finishReason = reason
            // The final chunk may be followed by `[DONE]` only; nothing more to read.
            isFinished = true
        }
    }
}

extension ChatCompletionsClient: RemoteChatClient {}

/// The client for a cloud model.
public enum CloudClient {
    public static func make(model: CloudModel, apiKey: String) -> any Corrector {
        ChatCompletionsClient(model: model, apiKey: apiKey)
    }
}
