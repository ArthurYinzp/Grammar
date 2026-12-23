import Foundation

/// Something that proofreads one chunk: Apple Intelligence, DeepSeek (`ChatCompletionsClient`), or a local
/// benchmark server (`LLMClient`). `ProofreadEngine` applies the same post-filters on all of them.
public protocol Corrector: Sendable {
    /// The model's raw corrected text for `text`. `system` is the session's fixed prompt (`Prompt.system(for:)`).
    func correct(_ text: String, system: String) async throws -> ModelReply
}

/// What a remote client must do for structured checks and reviews: one completion, optionally JSON.
public protocol JSONCompleting: Sendable {
    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply
}

/// A remote model that can both proofread text and perform JSON completions (DeepSeek).
public protocol RemoteChatClient: Corrector, JSONCompleting {}

/// A completed model request.
public struct ModelReply: Sendable {
    public var text: String
    /// The model hit its output cap (or stopped early): the text is cut off and must never be applied.
    public var truncated: Bool

    public init(text: String, truncated: Bool) {
        self.text = text
        self.truncated = truncated
    }
}

/// Why a model request failed.
public struct ModelFailure: Error, LocalizedError {
    public let message: String
    /// Every request would fail the same way (bad key, no credit, unknown model, rate limit): the check
    /// stops with this message instead of skipping each paragraph as unreliable.
    public var fatal: Bool
    /// A transient HTTP/network failure that is safe to retry with backoff.
    public var retryable: Bool

    public init(message: String, fatal: Bool = false, retryable: Bool = false) {
        self.message = message
        self.fatal = fatal
        self.retryable = retryable
    }

    public var errorDescription: String? { message }
}
