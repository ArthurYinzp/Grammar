import Foundation
import NaturalLanguage

/// Sentences and words of a text as UTF-16 ranges (NaturalLanguage tokenizers), shared by the rules.
public enum TextUnits {
    public static func sentences(in text: String) -> [NSRange] { tokens(text, unit: .sentence) }

    public static func words(in text: String) -> [NSRange] { tokens(text, unit: .word) }

    static func tokens(_ text: String, unit: NLTokenUnit) -> [NSRange] {
        let t = NLTokenizer(unit: unit)
        t.string = text
        var out: [NSRange] = []
        t.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            let ns = NSRange(r, in: text)
            // Trailing whitespace and line breaks belong to no sentence.
            let s = (text as NSString).substring(with: ns)
            let trimmed = s.utf16.count - (s.reversed().prefix { $0.isWhitespace }.map { String($0).utf16.count }.reduce(0, +))
            if trimmed > 0 { out.append(NSRange(location: ns.location, length: trimmed)) }
            return true
        }
        return out
    }

    /// Syllables in an English word (vowel groups, a silent final e, at least one).
    public static func syllables(_ word: String) -> Int {
        let w = word.lowercased().filter(\.isLetter)
        guard !w.isEmpty else { return 0 }
        if w.count <= 3 { return 1 }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var count = 0
        var previousVowel = false
        for c in w {
            let v = vowels.contains(c)
            if v && !previousVowel { count += 1 }
            previousVowel = v
        }
        if w.hasSuffix("e") && !w.hasSuffix("le") && count > 1 { count -= 1 }
        if w.hasSuffix("es") || w.hasSuffix("ed"), count > 1, !w.hasSuffix("ted"), !w.hasSuffix("ded"), !w.hasSuffix("ses") {
            count -= 1
        }
        return max(1, count)
    }
}

/// Fixed phrase → replacement rules on whole words, case-insensitive, keeping a capital first letter.
public struct PhraseRule: Hashable, Sendable {
    public var phrase: String
    public var replacement: String
    public var reason: String

    public init(_ phrase: String, _ replacement: String, _ reason: String) {
        self.phrase = phrase
        self.replacement = replacement
        self.reason = reason
    }

    private static let regexCacheLock = NSLock()
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]

    private static func regex(for phrase: String, caseSensitive: Bool) -> NSRegularExpression? {
        let key = (caseSensitive ? "1:" : "0:") + phrase
        regexCacheLock.lock()
        if let cached = regexCache[key] {
            regexCacheLock.unlock()
            return cached
        }
        regexCacheLock.unlock()
        let escaped = NSRegularExpression.escapedPattern(for: phrase).replacingOccurrences(of: " ", with: "\\s+")
        guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_\\-])\(escaped)(?![\\p{L}\\p{N}_\\-])",
                                                options: caseSensitive ? [] : [.caseInsensitive]) else { return nil }
        regexCacheLock.lock()
        if regexCache.count >= 512 { regexCache.removeAll() }
        regexCache[key] = re
        regexCacheLock.unlock()
        return re
    }

    /// Every match in `text`, with the replacement cased like the match.
    public func matches(in text: String, caseSensitive: Bool = false) -> [(range: NSRange, original: String, replacement: String)] {
        guard let re = Self.regex(for: phrase, caseSensitive: caseSensitive) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let original = ns.substring(with: m.range)
            return (m.range, original, Self.cased(replacement, like: original))
        }
    }

    /// `replacement` with the first letter upper-cased when `original` starts with a capital (and isn't all caps
    /// of one letter), all caps when `original` is all caps.
    static func cased(_ replacement: String, like original: String) -> String {
        guard let first = original.first, first.isUppercase, let r = replacement.first else { return replacement }
        let letters = original.filter(\.isLetter)
        if letters.count > 1, letters == letters.uppercased() { return replacement.uppercased() }
        return r.uppercased() + replacement.dropFirst()
    }
}
