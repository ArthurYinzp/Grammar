import Foundation
import GrammarCore

/// The CEFR level of English words (`word → level`), from a word list. A word the list doesn't have is "unknown", never
/// "too hard": technical terms and names aren't in such lists.
public struct WordLevels: Sendable {
    private let levels: [String: EnglishLevel]

    /// Duplicate entries (a word with several meanings) keep the lowest level.
    public init(_ entries: [(word: String, level: EnglishLevel)]) {
        levels = Dictionary(entries.map { ($0.word.lowercased(), $0.level) }, uniquingKeysWith: min)
    }

    public var isEmpty: Bool { levels.isEmpty }

    /// CEFR-J (to B2) and Octanove (C1, C2); see `Resources/WordLists/README.md`. A word in both keeps the lower level.
    public static let bundled = WordLevels(["cefrj", "octanove"].flatMap { WordList.lines($0) }.compactMap { line in
        let parts = line.split(separator: " ")
        guard parts.count == 2, let level = EnglishLevel(rawValue: String(parts[1])) else { return nil }
        return (String(parts[0]), level)
    })

    /// The level of a word or of its base form: the lowest that any reading gives.
    public func level(of word: String) -> EnglishLevel? {
        let w = word.lowercased()
        return levels[w] ?? Self.baseForms(of: w).compactMap { levels[$0] }.min()
    }

    /// Possible dictionary forms of an inflected word. Wrong guesses ("bus" → "bu") are harmless: they aren't in the list.
    static func baseForms(of w: String) -> [String] {
        var out: [String] = []
        func strip(_ suffix: String, _ endings: [String]) {
            guard w.hasSuffix(suffix), w.count >= suffix.count + 2 else { return }
            let stem = String(w.dropLast(suffix.count))
            out += endings.map { stem + $0 }
            // stopped → stop, bigger → big
            if endings.contains("e"), let last = stem.last, stem.dropLast().last == last { out.append(String(stem.dropLast())) }
        }
        strip("'s", [""])
        strip("s", [""])
        strip("es", [""])
        strip("ies", ["y"])
        strip("ed", ["", "e"])
        strip("ied", ["y"])
        strip("ing", ["", "e"])
        strip("er", ["", "e"])
        strip("ier", ["y"])
        strip("est", ["", "e"])
        strip("iest", ["y"])
        strip("ly", ["", "le"])
        strip("ily", ["y"])
        return out
    }
}

/// The bundled plain word lists.
enum WordList {
    static func lines(_ name: String) -> [Substring] {
        guard let url = BundledResources.directory("WordLists")?.appendingPathComponent(name + ".txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n")
    }

    /// The New Academic Word List: words that are frequent in papers of every subject.
    static let academic = Set(lines("nawl").map(String.init))

    static func isAcademic(_ word: String) -> Bool {
        academic.contains(word) || WordLevels.baseForms(of: word).contains(where: academic.contains)
    }
}

/// What a rewrite adds to the writer's own words: the words to look at for the level and for being real.
public enum RewriteVocabulary {
    /// The new words a version should not have.
    public struct Problems: Equatable, Sendable {
        /// Above the writer's level, in order.
        public var aboveLevel: [String] = []
        /// In no word list and unknown to the spelling checker.
        public var notWords: [String] = []

        /// A few harder words are fine; an invented word never is.
        public func isTooMany(for words: Int) -> Bool { !notWords.isEmpty || aboveLevel.count > max(1, words / 40) }
        var weight: Int { notWords.count * 100 + aboveLevel.count }
        var isEmpty: Bool { weight == 0 }

        /// Added to the user message of the one retry.
        var retryLine: String {
            var lines = ""
            if !aboveLevel.isEmpty {
                lines += "These words are above the writer's level. Use simpler, common words instead: "
                    + aboveLevel.prefix(20).joined(separator: ", ") + "\n"
            }
            if !notWords.isEmpty { lines += "These are not established English words. Do not use them: " + notWords.prefix(20).joined(separator: ", ") + "\n" }
            return lines
        }

        static func + (a: Problems, b: Problems) -> Problems {
            func joined(_ x: [String], _ y: [String]) -> [String] { x + y.filter { !x.contains($0) } }
            return Problems(aboveLevel: joined(a.aboveLevel, b.aboveLevel), notWords: joined(a.notWords, b.notWords))
        }
    }

    private static let word = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_@#/.’'-])\p{L}+(?:['’]\p{L}+)?(?![\p{N}_@/])"#)

    /// Lowercased words in reading order, without names and abbreviations: a capital counts only at the start of a sentence.
    static func words(in text: String) -> [String] {
        let ns = text as NSString
        return word.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let w = ns.substring(with: m.range).replacingOccurrences(of: "’", with: "'")
            guard w.count > 1 else { return nil }
            if w == w.lowercased() { return w }
            let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
            guard before.isEmpty || ".!?".contains(before.last!), w.dropFirst() == w.dropFirst().lowercased() else { return nil }
            return w.lowercased()
        }
    }

    /// The words of `version` that `original` has in no form, once each, in order.
    public static func introduced(in version: String, comparedWith original: String) -> [String] {
        func forms(_ w: String) -> Set<String> { Set([w] + WordLevels.baseForms(of: w)).filter { $0.count > 2 || $0 == w } }
        // Every word of the original counts as the writer's, names included.
        let ns = original as NSString
        var own = Set<String>()
        for m in word.matches(in: original, range: NSRange(location: 0, length: ns.length)) {
            own.formUnion(forms(ns.substring(with: m.range).lowercased().replacingOccurrences(of: "’", with: "'")))
        }
        var seen = Set<String>()
        return words(in: version).filter { own.isDisjoint(with: forms($0)) && seen.insert($0).inserted }
    }

    /// The added words worth looking up: academic, advanced, or in no list and long.
    static func newTerms(in version: String, comparedWith original: String, levels: WordLevels?) -> [String] {
        introduced(in: version, comparedWith: original).filter { w in
            if WordList.isAcademic(w) { return true }
            return (levels ?? .bundled).level(of: w).map { $0 >= .c1 } ?? (w.count >= 7)
        }
    }

    /// `isWord`: the system's spelling checker, given by the app.
    public static func problems(in version: String, original: String, context: CheckContext, levels: WordLevels?,
                                isWord: (@Sendable (String) async -> Bool)?) async -> Problems {
        var out = Problems()
        let own = Set(context.personalDictionary.words.flatMap { $0.split(separator: " ").map(String.init) })
        for w in introduced(in: version, comparedWith: original) where !own.contains(w) {
            if let found = levels?.level(of: w) {
                if let level = context.level, found > level { out.aboveLevel.append(w) }
            } else if !WordList.isAcademic(w), let isWord, await !isWord(w) {
                out.notWords.append(w)
            }
        }
        return out
    }

    typealias Rated = (text: String, problems: Problems)

    /// The versions that `ask` returns for `original`, with what is left of their problems. When a version has too many
    /// new words that are too hard or no words at all, `ask` runs once more with a line that names them, and per version
    /// the better answer stays. A version with a word nobody knows is left out, so the list may be empty.
    static func versions(of original: String, context: CheckContext, levels: WordLevels?, isWord: (@Sendable (String) async -> Bool)?,
                         ask: (_ extra: String) async throws -> [String]) async throws -> [Rated] {
        func rated(_ extra: String) async throws -> [Rated] {
            var out: [Rated] = []
            for v in try await ask(extra) {
                out.append((v, await problems(in: v, original: original, context: context, levels: levels, isWord: isWord)))
            }
            return out
        }
        let count = words(in: original).count
        var best = try await rated("")
        let bad = best.map(\.problems).filter { $0.isTooMany(for: count) }.reduce(Problems(), +)
        if !bad.isEmpty {
            do {
                let again = try await rated(bad.retryLine)
                best = best.enumerated().map { i, old in
                    guard again.indices.contains(i), again[i].problems.weight < old.problems.weight else { return old }
                    return again[i]
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The first answer stands.
            }
        }
        var seen = Set<String>()
        return best.filter { $0.problems.notWords.isEmpty && seen.insert($0.text).inserted }
    }
}
