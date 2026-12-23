import CryptoKit
import Foundation

/// The suggestions the user ignored, as salted hashes: never a word of the text.
///
/// An edit is remembered change by change (`Diff`), so it is recognised again alone or as part of a merged edit. A
/// change matches when it is the same change in the same sentence: most of the words around it are still there, so the
/// user may go on typing next to it, and the same mistake in another sentence is still offered.
struct IgnoredFixes: Codable, Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        /// The change itself. One that only adds or removes something is named by the word before and the word after it.
        var change: [String]
        /// The words of the sentence next to the change: those with a meaning of their own, and the small ones.
        var words: [String]
        var small: [String]
    }

    private var salt = UUID().uuidString
    /// Oldest first.
    private var entries: [Entry] = []

    /// Words kept on each side of the change.
    private static let reach = 8
    /// How much of the sentence must still be there.
    private static let share = 0.6

    private static let smallWords: Set<String> = [
        "a", "about", "after", "all", "also", "am", "an", "and", "any", "are", "as", "at", "be", "because", "been",
        "before", "but", "by", "can", "could", "did", "do", "does", "for", "from", "get", "had", "has", "have", "he",
        "her", "here", "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "just", "me", "more", "my",
        "no", "not", "now", "of", "on", "one", "or", "our", "out", "she", "should", "so", "some", "than", "that",
        "the", "their", "them", "then", "there", "these", "they", "this", "those", "to", "too", "up", "us", "very",
        "was", "we", "were", "what", "when", "which", "who", "will", "with", "would", "you", "your",
    ]

    var count: Int { entries.count }

    mutating func insert(_ edit: Edit, in text: String) {
        entries += Self.changes(of: edit).compactMap { change in
            guard !holds(change, in: text) else { return nil }
            return place(of: change, in: text).map(entry)
        }
    }

    mutating func keepLast(_ n: Int) { entries.removeFirst(max(0, entries.count - max(0, n))) }

    mutating func removeAll() { entries.removeAll() }

    /// Every change of `edit` was ignored here before.
    func contains(_ edit: Edit, in text: String) -> Bool {
        guard !entries.isEmpty, edit.range.location >= 0, NSMaxRange(edit.range) <= (text as NSString).length else { return false }
        let changes = Self.changes(of: edit)
        return !changes.isEmpty && changes.allSatisfy { holds($0, in: text) }
    }

    private func holds(_ change: Edit, in text: String) -> Bool {
        guard let place = place(of: change, in: text) else { return false }
        let same = entries.filter { $0.change.contains(where: place.change.contains) }
        guard !same.isEmpty else { return false }
        let new = entry(place)
        return same.contains { Self.sameSentence($0, new) }
    }

    /// The single changes of an edit, at their places in the text.
    private static func changes(of edit: Edit) -> [Edit] {
        Diff.edits(from: edit.original, to: edit.replacement, merge: false).map {
            Edit(range: NSRange(location: $0.range.location + edit.range.location, length: $0.range.length),
                 original: $0.original, replacement: $0.replacement)
        }
    }

    private static func sameSentence(_ a: Entry, _ b: Entry) -> Bool {
        func kept(_ x: [String], _ y: [String]) -> Double {
            let small = min(x.count, y.count)
            return small == 0 ? (x.isEmpty && y.isEmpty ? 1 : 0) : Double(Set(x).intersection(y).count) / Double(small)
        }
        // Little words alone tell no sentence from another: then all of them must be there.
        if a.words.isEmpty || b.words.isEmpty { return kept(a.words + a.small, b.words + b.small) == 1 }
        return kept(a.words, b.words) >= share && kept(a.words + a.small, b.words + b.small) >= share
    }

    /// The hashed names of a change, and the words around it (not hashed yet: most changes were never ignored).
    private func place(of change: Edit, in text: String) -> (what: String, change: [String], near: Set<String>)? {
        let ns = text as NSString
        guard change.range.location >= 0, NSMaxRange(change.range) <= ns.length else { return nil }
        let para = ns.paragraphRange(for: change.range)
        let sentence = SentenceSplitter.sentences(in: ns, range: para).first {
            $0.location <= change.range.location && change.range.location <= NSMaxRange($0)
        } ?? para
        func words(_ from: Int, _ to: Int) -> [String] {
            guard from < to else { return [] }
            return Diff.tokenize(ns.substring(with: NSRange(location: from, length: to - from))).map(\.text)
                .filter { $0.contains { $0.isLetter || $0.isNumber } }.map(PersonalPhrases.normalized)
        }
        let before = words(sentence.location, change.range.location)
        let after = words(NSMaxRange(change.range), NSMaxRange(sentence))
        let what = change.original + "\u{1F}" + change.replacement
        // Which word changed says enough; "add a comma" needs its place.
        let named = change.original.contains { $0.isLetter || $0.isNumber }
        let keys = named ? [what] : [before.last.map { what + "\u{1F}<" + $0 }, after.first.map { what + "\u{1F}>" + $0 }].compactMap { $0 }
        let near = Set(before.suffix(Self.reach) + after.prefix(Self.reach))
        return (what, (keys.isEmpty ? [what] : keys).map { hash($0, bytes: 16) }, near)
    }

    private func entry(_ place: (what: String, change: [String], near: Set<String>)) -> Entry {
        func hashes(_ words: Set<String>) -> [String] { words.map { hash(place.what + "\u{1F}" + $0, bytes: 4) }.sorted() }
        return Entry(change: place.change, words: hashes(place.near.subtracting(Self.smallWords)),
                     small: hashes(place.near.intersection(Self.smallWords)))
    }

    private func hash(_ s: String, bytes: Int) -> String {
        SHA256.hash(data: Data((salt + "\u{1F}" + s).utf8)).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
}
