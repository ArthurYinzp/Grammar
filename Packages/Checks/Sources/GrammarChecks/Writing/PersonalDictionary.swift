import Foundation
import GrammarCore

/// Words and phrases the user taught Grammar (Settings › Writing › Personal dictionary, one per line or separated by
/// commas): a fix that touches one of them in the text is never offered, whichever check found it.
public struct PersonalDictionary: Hashable, Sendable, Codable {
    public private(set) var words: Set<String>

    public init(_ words: [String] = []) {
        self.words = Set(words.map(PersonalPhrases.normalized).filter { !$0.isEmpty })
    }

    public static func parse(_ text: String) -> PersonalDictionary {
        PersonalDictionary(text.split { $0.isNewline || $0 == "," }.map(String.init))
    }

    public var isEmpty: Bool { words.isEmpty }

    /// True when `text` holds a dictionary word or phrase on its own.
    public func protects(_ text: String) -> Bool { !isEmpty && !PersonalPhrases(words).ranges(in: text).isEmpty }

    /// The items whose edit leaves every dictionary word and phrase of `text` alone. The edits' ranges are in `text`.
    public func filter<Item>(_ items: [Item], in text: String, edit: (Item) -> Edit) -> [Item] {
        guard !isEmpty, !items.isEmpty else { return items }
        let mine = PersonalPhrases(words).ranges(in: text)
        return mine.isEmpty ? items : items.filter { !PersonalPhrases.touches(edit($0).range, mine) }
    }

    public func filter(_ edits: [Edit], in text: String) -> [Edit] { filter(edits, in: text) { $0 } }
}
