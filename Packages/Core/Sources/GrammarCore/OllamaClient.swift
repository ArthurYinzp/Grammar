import Foundation

/// Status snapshot for a remote Ollama server (e.g. over Tailscale).
public struct OllamaStatus: Equatable, Sendable {
    public var isOnline: Bool
    public var isModelLoaded: Bool
    public var latencyMs: Int?
    public var checkedAt: Date?
    public var isWaking: Bool
    public var errorMessage: String?

    public init(
        isOnline: Bool = false,
        isModelLoaded: Bool = false,
        latencyMs: Int? = nil,
        checkedAt: Date? = nil,
        isWaking: Bool = false,
        errorMessage: String? = nil
    ) {
        self.isOnline = isOnline
        self.isModelLoaded = isModelLoaded
        self.latencyMs = latencyMs
        self.checkedAt = checkedAt
        self.isWaking = isWaking
        self.errorMessage = errorMessage
    }

    public static let unknown = OllamaStatus()
}

/// Pure Swift client for a remote Ollama server using `POST /api/chat`.
public struct OllamaClient: RemoteChatClient {
    public static let defaultBaseURLString = "http://127.0.0.1:11434"
    public static let defaultModel = "gemma4:e2b"
    public static let defaultKeepAlive = "30m"

    public var baseURL: URL
    public var model: String
    public var keepAlive: String
    public var timeout: TimeInterval
    public var session: URLSession
    /// Extra attempts for transient failures (408, 429, 5xx, lost connection, blank JSON).
    public var maxRetries: Int
    public var retryBaseDelay: TimeInterval
    public var sleeper: @Sendable (TimeInterval) async throws -> Void

    public init(
        baseURL: URL,
        model: String = Self.defaultModel,
        keepAlive: String = Self.defaultKeepAlive,
        timeout: TimeInterval = 45,
        session: URLSession = .shared,
        maxRetries: Int = 2,
        retryBaseDelay: TimeInterval = 0.5,
        sleeper: @escaping @Sendable (TimeInterval) async throws -> Void = { delay in
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        }
    ) {
        self.baseURL = baseURL
        self.model = model
        self.keepAlive = keepAlive
        self.timeout = timeout
        self.session = session
        self.maxRetries = max(0, maxRetries)
        self.retryBaseDelay = max(0, retryBaseDelay)
        self.sleeper = sleeper
    }

    /// True when `url` targets this Mac's loopback interface (`localhost`, `127.0.0.1`, `::1`).
    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    public static func outputLimit(for text: String) -> Int {
        text.utf16.count * 2 + 200
    }

    // MARK: - Request Builder

    public func chatBody(
        messages: [[String: String]],
        json: Bool = false,
        maxTokens: Int? = nil,
        keepAlive overrideKeepAlive: String? = nil
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "think": false,
            "stream": false,
        ]
        if json {
            body["format"] = "json"
        }
        let ka = overrideKeepAlive ?? keepAlive
        if !ka.isEmpty {
            body["keep_alive"] = ka
        }
        var options: [String: Any] = ["temperature": 0]
        if let maxTokens {
            options["num_predict"] = maxTokens
        }
        body["options"] = options
        return body
    }

    private func chatURL() -> URL {
        baseURL.appendingPathComponent("api/chat")
    }

    // MARK: - Corrector

    public func correct(_ text: String, system: String) async throws -> LLMClient.Reply {
        try await complete(
            user: Prompt.user(text),
            system: system,
            json: false,
            maxTokens: LLMClient.maxTokens(for: text),
            outputLimit: Self.outputLimit(for: text)
        )
    }

    // MARK: - JSONCompleting

    public func complete(
        user: String,
        system: String,
        json: Bool = false,
        maxTokens: Int,
        outputLimit: Int = .max
    ) async throws -> LLMClient.Reply {
        let messages: [[String: String]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": user],
        ]
        let payload = chatBody(messages: messages, json: json, maxTokens: maxTokens)
        return try await sendChatWithRetries(payload: payload, json: json, timeout: timeout, outputLimit: outputLimit)
    }

    // MARK: - Wake & Health

    /// Sends a minimal `/api/chat` request so Ollama loads `model` into memory with `keep_alive`.
    @discardableResult
    public func wake(keepAlive overrideKeepAlive: String? = nil, timeout: TimeInterval = 120) async throws -> Int {
        let start = CFAbsoluteTimeGetCurrent()
        let payload = chatBody(
            messages: [["role": "user", "content": "hi"]],
            json: false,
            maxTokens: 1,
            keepAlive: overrideKeepAlive ?? keepAlive
        )
        _ = try await sendChat(payload: payload, timeout: timeout, outputLimit: .max, allowNonStop: true)
        return Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
    }

    /// Checks whether the server is reachable and whether `model` is currently loaded in memory.
    public func checkStatus(timeout: TimeInterval = 5) async -> OllamaStatus {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            var tagsReq = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
            tagsReq.httpMethod = "GET"
            tagsReq.timeoutInterval = timeout
            let (_, tagsResp) = try await session.data(for: tagsReq)
            let statusCode = (tagsResp as? HTTPURLResponse)?.statusCode ?? -1
            let latency = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
            guard statusCode == 200 else {
                return OllamaStatus(
                    isOnline: false,
                    isModelLoaded: false,
                    latencyMs: latency,
                    checkedAt: Date(),
                    isWaking: false,
                    errorMessage: String(localized: "Ollama returned HTTP \(statusCode)")
                )
            }

            let loaded = await isModelLoaded(timeout: timeout)
            return OllamaStatus(
                isOnline: true,
                isModelLoaded: loaded,
                latencyMs: latency,
                checkedAt: Date(),
                isWaking: false,
                errorMessage: nil
            )
        } catch is CancellationError {
            return OllamaStatus(checkedAt: Date(), errorMessage: nil)
        } catch let urlError as URLError {
            return OllamaStatus(
                isOnline: false,
                isModelLoaded: false,
                latencyMs: nil,
                checkedAt: Date(),
                isWaking: false,
                errorMessage: Self.describe(urlError)
            )
        } catch {
            return OllamaStatus(
                isOnline: false,
                isModelLoaded: false,
                latencyMs: nil,
                checkedAt: Date(),
                isWaking: false,
                errorMessage: error.localizedDescription
            )
        }
    }

    /// Matches a running model name from `/api/ps` against the configured target model.
    /// An untagged name (e.g. `gemma4`) matches `:latest` only, never a different tag such as `:e2b` or `:26b`.
    public static func matchesLoadedModel(candidate: String, target: String) -> Bool {
        let name = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wanted = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !wanted.isEmpty else { return false }
        if name == wanted { return true }
        if !wanted.contains(":"), name == wanted + ":latest" { return true }
        if !name.contains(":"), wanted == name + ":latest" { return true }
        return false
    }

    private func isModelLoaded(timeout: TimeInterval) async -> Bool {
        var psReq = URLRequest(url: baseURL.appendingPathComponent("api/ps"))
        psReq.httpMethod = "GET"
        psReq.timeoutInterval = timeout
        guard let (data, resp) = try? await session.data(for: psReq),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]]
        else { return false }

        return models.contains { entry in
            let name = entry["name"] as? String ?? entry["model"] as? String ?? ""
            return Self.matchesLoadedModel(candidate: name, target: model)
        }
    }

    // MARK: - Transport

    private func sendChatWithRetries(
        payload: [String: Any],
        json: Bool,
        timeout: TimeInterval,
        outputLimit: Int,
        allowNonStop: Bool = false
    ) async throws -> LLMClient.Reply {
        var attempt = 0
        while true {
            do {
                let reply = try await sendChat(
                    payload: payload,
                    timeout: timeout,
                    outputLimit: outputLimit,
                    allowNonStop: allowNonStop
                )
                let blankJSON = json && reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if blankJSON, attempt < maxRetries {
                    try await sleeper(ChatCompletionsClient.retryDelay(attempt: attempt, base: retryBaseDelay))
                    attempt += 1
                    continue
                }
                return reply
            } catch {
                if Task.isCancelled { throw CancellationError() }
                let retryable = (error as? LLMClient.Failure)?.retryable ?? false
                guard retryable, attempt < maxRetries else { throw error }
                try await sleeper(ChatCompletionsClient.retryDelay(attempt: attempt, base: retryBaseDelay))
                attempt += 1
            }
        }
    }

    private func sendChat(
        payload: [String: Any],
        timeout: TimeInterval,
        outputLimit: Int,
        allowNonStop: Bool = false
    ) async throws -> LLMClient.Reply {
        var req = URLRequest(url: chatURL())
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            let retryable = urlError.code == .timedOut || urlError.code == .networkConnectionLost
                || urlError.code == .cannotConnectToHost || urlError.code == .notConnectedToInternet
            throw LLMClient.Failure(message: Self.describe(urlError), fatal: false, retryable: retryable)
        }

        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let detail = (json?["error"] as? String)
                ?? String(decoding: data.prefix(200), as: UTF8.self)
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = trimmed.isEmpty
                ? String(localized: "Ollama returned HTTP \(status)")
                : String(localized: "Ollama returned HTTP \(status): \(trimmed.prefix(200))")
            let retryable = status == 408 || status == 429 || status >= 500
            let fatal = (400..<500).contains(status) && !retryable
            throw LLMClient.Failure(message: msg, fatal: fatal, retryable: retryable)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String
        else {
            throw LLMClient.Failure(message: String(localized: "Unexpected response from Ollama server"))
        }

        let done = json["done"] as? Bool ?? false
        let doneReason = json["done_reason"] as? String
        let hitLimit = content.utf16.count > outputLimit
        let truncated = !allowNonStop && (!done || doneReason == "length" || hitLimit)
        return LLMClient.Reply(text: content, truncated: truncated)
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: return String(localized: "Ollama timed out")
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return String(localized: "Cannot reach Ollama host")
        case .appTransportSecurityRequiresSecureConnection:
            // Info.plist allows plain http only for this Mac, the local network and Tailscale.
            return String(localized: "Use https:// for this server. http:// works only on this Mac, your local network and Tailscale")
        case .notConnectedToInternet, .networkConnectionLost:
            return String(localized: "Network connection to Ollama lost")
        default:
            return String(localized: "Ollama network error: \(error.localizedDescription)")
        }
    }
}
