import Foundation

/// The backend a check uses. With online checks enabled, Grammar runs Apple's built-in model and DeepSeek together
/// (dual mode): Apple's model checks on this Mac and DeepSeek reviews the same text (`AdvancedChecker`). Where Apple's
/// model can't answer (macOS 14/15, turned off, not ready), DeepSeek checks on its own if online checks are enabled.
/// A legacy explicit choice of DeepSeek (`modelSource = cloud`) keeps DeepSeek as the base checker too, so the
/// migration to dual mode never silently downgrades a user's chosen backend to Apple's model.
/// One pure rule; the app's `ModelController` turns `.apple` and `.cloud` into a `Corrector`.
public enum ModelBackend: Equatable, Sendable {
    case apple
    /// Remote Ollama server checks first (e.g. over Tailscale).
    case ollama
    /// DeepSeek checks alone (Apple's model can't answer).
    case cloud
    /// Nothing can check: Apple's model can't answer (why) and no DeepSeek key is saved.
    case unusable(AppleModelAvailability)

    public static func choose(apple: AppleModelAvailability, cloudKey: Bool,
                              prefersCloudBase: Bool = false,
                              ollamaEnabled: Bool = false) -> ModelBackend {
        if ollamaEnabled { return .ollama }
        if prefersCloudBase, cloudKey { return .cloud }
        if apple.isAvailable { return .apple }
        return cloudKey ? .cloud : .unusable(apple)
    }

    /// DeepSeek's advanced review runs when a key is saved and the user has not switched online checks off.
    public static func runsAdvancedReview(cloudKey: Bool) -> Bool { cloudKey }
}

/// Runs the normal on-device checker first. If Apple's model cannot answer (for example the system reports
/// `.available` while ModelManager is still preparing its assets), a saved DeepSeek key takes over the basic
/// spelling-and-grammar pass for that request. The advanced DeepSeek review stays a separate pass.
public struct FallbackCorrector: Corrector {
    public let primary: any Corrector
    public let fallback: (any Corrector)?

    public init(primary: any Corrector, fallback: (any Corrector)?) {
        self.primary = primary
        self.fallback = fallback
    }

    public func correct(_ text: String, system: String) async throws -> LLMClient.Reply {
        do {
            return try await primary.correct(text, system: system)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LLMClient.Failure {
            guard !Task.isCancelled, let fallback else { throw error }
            return try await fallback.correct(text, system: system)
        }
    }
}
