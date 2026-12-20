import Foundation

/// The cloud provider the user brings their own API key for (BYOK): DeepSeek, through the Chat Completions API
/// (`POST {baseURL}/chat/completions`, `ChatCompletionsClient`). One case, so the type stays where a provider is
/// named (keys, messages, the popover).
public enum CloudProvider: String, CaseIterable, Sendable {
    case deepSeek = "deepseek"

    /// DeepSeek has no zero-data-retention option: Settings says so.
    public var retainsData: Bool { true }

    public var name: String { "DeepSeek" }

    /// The API root; `ChatCompletionsClient` appends `chat/completions`, `DeepSeekBalance` `user/balance`.
    public var baseURL: URL { URL(string: "https://api.deepseek.com/")! }

    /// Where the user creates a key.
    public var keysPage: URL { URL(string: "https://platform.deepseek.com/api_keys")! }

    /// Where the user tops up.
    public var topUpPage: URL { URL(string: "https://platform.deepseek.com/top_up")! }

    /// Placeholder for the key field.
    public var keyPlaceholder: String { "sk-…" }

    /// A pasted key that can't be a DeepSeek key, with the reason. Nil when it looks right.
    public func keyProblem(_ key: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { return String(localized: "Paste a key first.") }
        if k.contains(where: \.isWhitespace) { return String(localized: "A key has no spaces.") }
        if k.hasPrefix("sk-or-") || k.hasPrefix("sk-proj-") || !k.hasPrefix("sk-") {
            return String(localized: "DeepSeek keys start with “sk-”.")
        }
        return nil
    }
}

/// A cloud model with the request settings that work for it (PLAN.md §4 "Reasoning controls differ by model").
public struct CloudModel: Hashable, Sendable, Identifiable {
    /// The provider's model ID ("deepseek-flash").
    public let id: String
    public let name: String
    public let provider: CloudProvider
    /// `reasoning.effort` to send ("none" turns thinking off; DeepSeek: `thinking.type` "disabled"). Nil sends no
    /// reasoning settings.
    public var reasoningEffort: String?
    /// The model accepts `temperature` (most reasoning models reject it).
    public var supportsTemperature: Bool

    public init(id: String, name: String, provider: CloudProvider, reasoningEffort: String? = nil,
                supportsTemperature: Bool = false) {
        self.id = id
        self.name = name
        self.provider = provider
        self.reasoningEffort = reasoningEffort
        self.supportsTemperature = supportsTemperature
    }

    /// A model ID the user typed in: no reasoning or temperature settings.
    public static func custom(_ id: String, provider: CloudProvider) -> CloudModel {
        CloudModel(id: id, name: id, provider: provider)
    }

    public var isCustom: Bool { !CloudCatalog.models(for: provider).contains { $0.id == id } }
}

/// DeepSeek models offered for BYOK.
public enum CloudCatalog {
    public static let all: [CloudModel] = [
        // DeepSeek (api-docs.deepseek.com, 2026-12-14): `deepseek-flash` is V4.1 Flash, `deepseek-v4-pro` V4 Pro.
        // Thinking off; temperature is honoured only without thinking. Not benchmarked yet.
        CloudModel(id: "deepseek-flash", name: "DeepSeek Flash", provider: .deepSeek,
                   reasoningEffort: "none", supportsTemperature: true),
        CloudModel(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", provider: .deepSeek,
                   reasoningEffort: "none", supportsTemperature: true),
    ]

    public static func models(for provider: CloudProvider) -> [CloudModel] {
        all.filter { $0.provider == provider }
    }

    /// The default: DeepSeek Flash.
    public static func recommended(for provider: CloudProvider) -> CloudModel {
        models(for: provider)[0]
    }

    /// The catalog entry for `id`, or a custom model when the user typed an ID that isn't listed. Nil or empty
    /// gives the default.
    public static func model(id: String?, provider: CloudProvider) -> CloudModel {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return recommended(for: provider)
        }
        return models(for: provider).first { $0.id == id } ?? .custom(id, provider: provider)
    }
}
