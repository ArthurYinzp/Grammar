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
