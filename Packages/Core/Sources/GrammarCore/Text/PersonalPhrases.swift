import Foundation

/// The words and phrases of the personal dictionary, found in a text: as a whole ("Cardiff", not "Cardiffian"), in any
/// case, with any white space between the words of a phrase, and with a possessive ending ("Cardiff's").
public struct PersonalPhrases: Sendable {
    private let regex: NSRegularExpression?

    public init(_ phrases: some Sequence<String>) {
        // Longest first: "machine learning" before "machine" where both start.
        let patterns = Set(phrases.map(Self.normalized)).subtracting([""]).sorted { ($0.count, $0) > ($1.count, $1) }
            .map(Self.pattern)
        // The lookahead takes no characters, so phrases that share a word are all found.
        regex = patterns.isEmpty ? nil : Self.compiled(
            #"(?<![\p{L}\p{M}\p{N}-])(?<![\p{L}\p{M}\p{N}]['’])(?=("# + patterns.joined(separator: "|")
                + #")(?:['’]s)?(?!['’]?[\p{L}\p{M}\p{N}]|-))"#)
    }

    /// The dictionary is the same for thousands of edits: one compiled pattern serves them all.
    private static func compiled(_ pattern: String) -> NSRegularExpression? {
        if let hit = cache.object(forKey: pattern as NSString) { return hit }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        cache.setObject(regex, forKey: pattern as NSString)
        return regex
    }

    private nonisolated(unsafe) static let cache = {
        let c = NSCache<NSString, NSRegularExpression>()
        c.countLimit = 64
        return c
    }()

    /// Lowercased, one space between the words, straight apostrophes: how phrases are compared.
    public static func normalized(_ phrase: String) -> String {
        phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func pattern(_ phrase: String) -> String {
        phrase.split(separator: " ").map {
            NSRegularExpression.escapedPattern(for: String($0)).replacingOccurrences(of: "'", with: "['’]")
        }.joined(separator: #"\s+"#)
    }

    /// Where the phrases are in `text`.
    public func ranges(in text: String) -> [NSRange] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { $0.range(at: 1) }
    }

    /// `edit` changes, covers or cuts into a phrase of `text`. Text added next to a phrase doesn't.
    public static func touches(_ edit: NSRange, _ phrases: [NSRange]) -> Bool {
        phrases.contains { p in
            edit.length == 0 ? p.location < edit.location && edit.location < NSMaxRange(p)
                : NSIntersectionRange(p, edit).length > 0
        }
    }

    /// `edit` would leave a phrase of `text` changed: it cuts into one, or covers one its replacement no longer has.
    public func changed(by edit: Edit, in text: String) -> Bool {
        let ns = text as NSString
        return ranges(in: text).contains { p in
            guard Self.touches(edit.range, [p]) else { return false }
            let covered = edit.range.location <= p.location && NSMaxRange(p) <= NSMaxRange(edit.range)
            return !covered || PersonalPhrases([ns.substring(with: p)]).ranges(in: edit.replacement).isEmpty
        }
    }
}
