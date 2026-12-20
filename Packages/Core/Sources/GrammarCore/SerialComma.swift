import Foundation

/// The serial (Oxford) comma: the comma before the "and" or "or" that ends a list of three or more ("apples,
/// pears, and plums"). Settings › Writing › "Oxford comma" (`CheckOptions.oxfordComma`, default off).
///
/// Gemma 4 adds it to nearly every list (E4B: 35 of 36 list sentences, US and UK prompt, 2026-12-05) and
/// never removes one. Off, `EditFilter` drops a fix that only adds one; on, it keeps those and drops a fix
/// that only removes one. Precision-first: a comma that may join two clauses, or a list that may not be one,
/// counts as no serial comma, so its fix stays.
public enum SerialComma {
    /// Words after "and" / "or" that start a new clause ("…, and she left"), not a list's last item.
    static let clauseStarts: Set<String> = ["i", "we", "you", "he", "she", "it", "they", "there", "this", "that",
                                            "these", "those", "then", "so", "yet", "also", "not", "is", "are",
                                            "was", "were", "will", "can", "do", "does", "did", "have", "has", "had"]
    static let sentenceBreaks = CharacterSet(charactersIn: ".!?;:\n\r")

    /// The conjunctions that end a list.
    static let conjunctions: Set<String> = ["and", "or"]

    // MARK: Spotting a change

    /// +1 when the edit only adds a serial comma, −1 when it only removes one, 0 otherwise. A serial comma
    /// sits before "and" / "or" followed by a word that doesn't start a clause, with another comma earlier in
    /// the sentence and a short item (1–4 words) between them. Plain text rules, so it works on any reply.
    static func change(_ e: Edit, in chunk: String) -> Int {
        let oc = e.original.filter { $0 == "," }.count, rc = e.replacement.filter { $0 == "," }.count
        guard abs(rc - oc) == 1 else { return 0 }
        func bare(_ s: String) -> String {
            EditFilter.collapseSpace(s.replacingOccurrences(of: ",", with: "")).trimmingCharacters(in: .whitespaces)
        }
        guard bare(e.original) == bare(e.replacement) else { return 0 }
        let added = rc > oc
        let withComma = added ? e.replacement : e.original, without = added ? e.original : e.replacement
        // Where the toggled comma sits in `withComma`.
        let a = Diff.tokenize(without), b = Diff.tokenize(withComma)
        var commaAt: Int?
        for op in Diff.align(a, b) {
            switch op {
            case .ins(let j) where b[j].text == ",": commaAt = b[j].range.location
            case .del(let i) where a[i].text == ",": return 0
            default: break
            }
        }
        guard let at = commaAt else { return 0 }
        let ns = chunk as NSString, w = withComma as NSString
        let before = ns.substring(to: e.range.location) + w.substring(to: at)
        let after = w.substring(from: at + 1) + ns.substring(from: NSMaxRange(e.range))
        return shapeFits(before: before, after: after) ? (added ? 1 : -1) : 0
    }

    /// The text around a comma (or the place for one) has a list's shape: a conjunction and a non-clause word
    /// after it; a word or closing mark before it; an earlier comma in the sentence with 1–4 words between.
    static func shapeFits(before: String, after: String) -> Bool {
        let conj = conjunctions
        let next = after.split(whereSeparator: { $0.isWhitespace }).prefix(2).map { $0.lowercased() }
        guard after.first?.isWhitespace == true, next.count == 2, conj.contains(next[0]),
              let word = next[1].split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init),
              !clauseStarts.contains(word) else { return false }
        guard let last = before.last, last.isLetter || last.isNumber || ")\"'”’".contains(last) else { return false }
        let sentence = sentenceTail(before)
        let items = sentence.split(separator: ",", omittingEmptySubsequences: false)
        guard items.count >= 2 else { return false }
        let item = items.last!.split(whereSeparator: { $0.isWhitespace })
        return (1...4).contains(item.count) && items.last!.first?.isWhitespace == true
            && !item.contains(where: { conj.contains($0.lowercased()) })
    }

    /// `text` after its last sentence break.
    static func sentenceTail(_ text: String) -> Substring {
        guard let r = text.rangeOfCharacter(from: sentenceBreaks, options: .backwards) else { return text[...] }
        return text[r.upperBound...]
    }
}
