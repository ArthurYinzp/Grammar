import Foundation

/// The tones Grammar detects and writes towards (Grammarly's set, trimmed to what a reader can tell apart).
public enum Tone: String, CaseIterable, Hashable, Sendable, Codable {
    case formal, academic, confident, friendly, neutral, persuasive, empathetic, direct, optimistic, cautious

    public var title: String { rawValue.capitalized }
}
