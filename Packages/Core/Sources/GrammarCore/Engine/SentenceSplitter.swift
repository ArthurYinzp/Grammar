import Foundation

/// Pure UTF-16 sentence boundary, active-word, and sentence-end restoration utilities shared across
/// `CheckPipeline`, `CheckScheduler`, `ProofreadEngine`, and `FixList`.
public enum SentenceSplitter {
    private static let trailingWhitespaceRE = try! NSRegularExpression(pattern: #"\s+$"#)
    private static let trailingCommaOrSemiRE = try! NSRegularExpression(pattern: #"[,;:]+$"#)

    /// Trimmed sentence ranges (absolute UTF-16) inside paragraph `range`. Together they hold every
    /// non-space character of the paragraph; only the whitespace between them is left out.
    public static func sentences(in ns: NSString, range: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        ns.enumerateSubstrings(in: range, options: [.bySentences, .substringNotRequired]) { _, r, _, _ in
            if let t = trimmed(ns, r) { out.append(t) }
        }
        // Whatever the tokenizer left out (it shouldn't) would be missed by the check: fall back to one unit.
        let visible = ns.substring(with: range).filter { !$0.isWhitespace }.utf16.count
        let inSentences = out.map { ns.substring(with: $0).filter { !$0.isWhitespace }.utf16.count }.reduce(0, +)
        if out.isEmpty || inSentences != visible { return [range] }
        return out
    }

    public static func trimmed(_ ns: NSString, _ r: NSRange) -> NSRange? {
        var lo = r.location, hi = NSMaxRange(r)
        let ws = CharacterSet.whitespacesAndNewlines
        func isSpace(_ i: Int) -> Bool { UnicodeScalar(ns.character(at: i)).map(ws.contains) ?? false }
        while lo < hi, isSpace(lo) { lo += 1 }
        while hi > lo, isSpace(hi - 1) { hi -= 1 }
        return hi > lo ? NSRange(location: lo, length: hi - lo) : nil
    }

    /// The word the caret sits right after (Latin letters, digits, apostrophes, hyphens), when nothing word-like
    /// follows the caret: the word that may still be being typed. Nil when the caret is after a space, punctuation,
    /// or committed Chinese text (IME commits complete characters), or inside a word.
    public static func wordBeingTyped(in ns: NSString, caret: Int) -> NSRange? {
        guard caret > 0, caret <= ns.length else { return nil }
        func isWord(_ i: Int) -> Bool {
            guard let u = UnicodeScalar(ns.character(at: i)) else { return true }  // a surrogate half: emoji or rare letter
            if ScriptChecks.isChinese(u) { return false }
            return CharacterSet.alphanumerics.contains(u) || "'’-_".unicodeScalars.contains(u)
        }
        guard isWord(caret - 1), caret == ns.length || !isWord(caret) else { return nil }
        var start = caret - 1
        while start > 0, isWord(start - 1) { start -= 1 }
        return NSRange(location: start, length: caret - start)
    }

    /// True when an edit's range changes the word or adds text right next to it.
    public static func touchesWord(_ range: NSRange, _ word: NSRange) -> Bool {
        range.location <= NSMaxRange(word) && NSMaxRange(range) >= word.location
    }

    /// A cached unit's correction with its sentence end put back when the model dropped it but the next
    /// sentence still starts as written.
    public static func keepingSentenceEnd(_ written: String, _ fixed: String, nextWritten: String, nextFixed: String) -> String {
        let a = nextWritten.first { $0.isLetter || $0.isNumber }
        let b = nextFixed.first { $0.isLetter || $0.isNumber }
        guard let first = a, b == first else { return fixed }
        return restoringEnd(written, fixed)
    }

    /// `fixed` with the sentence end of `written` put back when the model dropped it (or put a comma or
    /// semicolon in its place).
    public static func restoringEnd(_ written: String, _ fixed: String) -> String {
        let enders = CharacterSet(charactersIn: ".!?…")
        let w = written.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = String(String.UnicodeScalarView(w.unicodeScalars.reversed().prefix { enders.contains($0) }.reversed()))
        guard !ending.isEmpty else { return fixed }
        let fixedNS = fixed as NSString
        let body = trailingWhitespaceRE.stringByReplacingMatches(
            in: fixed, range: NSRange(location: 0, length: fixedNS.length), withTemplate: "")
        let tail = String(fixed.dropFirst(body.count))
        guard let last = body.unicodeScalars.last, !enders.contains(last) else { return fixed }
        let bodyNS = body as NSString
        let kept = trailingCommaOrSemiRE.stringByReplacingMatches(
            in: body, range: NSRange(location: 0, length: bodyNS.length), withTemplate: "")
        return kept + ending + tail
    }
}
