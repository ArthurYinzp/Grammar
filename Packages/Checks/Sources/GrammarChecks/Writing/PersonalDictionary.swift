import Foundation
import GrammarCore

/// Words the user taught Grammar (Settings › Writing › Personal dictionary): a fix whose original holds one of them
/// as a whole word is never offered, whichever check found it.
public struct PersonalDictionary: Hashable, Sendable, Codable {
    public private(set) var words: Set<String>

    public init(_ words: [String] = []) {
        self.words = Set(words.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    public static func parse(_ text: String) -> PersonalDictionary {
        PersonalDictionary(text.split { $0.isNewline || $0 == "," }.map(String.init))
    }

    public var isEmpty: Bool { words.isEmpty }

    /// True when `original` contains a dictionary word on its own.
    public func protects(_ original: String) -> Bool {
        guard !words.isEmpty else { return false }
        let parts = original.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }
        return parts.contains { part in
            var w = String(part)
            if words.contains(w) { return true }
            for suffix in ["'s", "’s", "'", "’"] where w.hasSuffix(suffix) { w.removeLast(suffix.count) }
            return words.contains(w)
        }
    }

    public func filter(_ edits: [Edit]) -> [Edit] { words.isEmpty ? edits : edits.filter { !protects($0.original) } }
}
