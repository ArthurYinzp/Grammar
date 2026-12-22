import Foundation

/// One contiguous change: replace `range` (UTF-16, relative to the original text) with `replacement`.
public struct Edit: Equatable, Sendable {
    public var range: NSRange
    public var original: String
    public var replacement: String

    public init(range: NSRange, original: String, replacement: String) {
        self.range = range
        self.original = original
        self.replacement = replacement
    }
}

extension Edit {
    /// Maximum UTF-16 units expanded on either side when snapping an edit to whole-word boundaries.
    private static let maxAnchorExpansion = 64

    /// The same change written with no whitespace at either end of `replacement` and without starting or ending in
    /// the middle of a spaced-script word, for `text` (which `range` refers to):
    /// - An end that is whitespace takes the neighbouring word along ("" → "it " before "doesn’t" becomes
    ///   "doesn’t" → "it doesn’t"), or one composed character for punctuation/emoji/CJK. Some apps trim whitespace
    ///   from the ends of pasted text (Slack pasted "it" and gave "itdoesn’t", 2026-11-23), while taking only a
    ///   single letter ("d" → "it d") leaves the paste boundary mid-word so apps with Smart Copy/Paste insert a
    ///   space inside the word ("it d oesn’t").
    /// - An edit whose boundary already sits between two word characters is likewise expanded to the word boundary.
    /// A neighbour that is whitespace, a line break or an object replacement character (a mention, an attachment)
    /// is never taken, so the write stays inside its paragraph and never covers an object; that end stays as it was.
    public func anchored(in text: String) -> Edit {
        let ns = text as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length, ns.substring(with: range) == original else { return self }
        var out = self

        let needLeftSpace = out.replacement.first?.isWhitespace == true
        let needLeftWord = !needLeftSpace && out.range.location > 0
            && Self.hasSpacedWordStart(original: out.original, replacement: out.replacement)
        if (needLeftSpace || needLeftWord), out.range.location > 0 {
            let take = Self.anchorSpanLeft(before: out.range.location, in: ns, requireWord: !needLeftSpace)
            if take.length > 0 {
                let prefix = ns.substring(with: take)
                out.range = NSRange(location: take.location, length: NSMaxRange(out.range) - take.location)
                out.original = prefix + out.original
                out.replacement = prefix + out.replacement
            }
        }

        let needRightSpace = out.replacement.last?.isWhitespace == true
        let needRightWord = !needRightSpace && NSMaxRange(out.range) < ns.length
            && Self.hasSpacedWordEnd(original: out.original, replacement: out.replacement)
        if (needRightSpace || needRightWord), NSMaxRange(out.range) < ns.length {
            let take = Self.anchorSpanRight(from: NSMaxRange(out.range), in: ns, requireWord: !needRightSpace)
            if take.length > 0 {
                let suffix = ns.substring(with: take)
                out.range.length += take.length
                out.original += suffix
                out.replacement += suffix
            }
        }
        return out
    }

    /// True when `after` (the field's text after a write) shows `replacement` landed at `range` of `before`
    /// without corrupting the immediate text after `range` (such as Smart Copy/Paste injecting an extra space
    /// inside a word or doubling a space). Quotes and NBSP are folded (`QuoteFolding`); distant text further down
    /// the field isn't compared because some apps report it slightly differently after an edit.
    public static func matchesAppliedWrite(before: String, after: String, range: NSRange, replacement: String) -> Bool {
        guard after != before else { return false }
        let bns = before as NSString
        guard range.location >= 0, NSMaxRange(range) <= bns.length else { return false }
        let prefix = QuoteFolding.fold(bns.substring(to: range.location) + replacement)
        let rest = bns.substring(from: NSMaxRange(range))
        let tail = writeBoundaryTail(of: rest)
        let expected = prefix + tail
        let afterNS = QuoteFolding.fold(after) as NSString
        guard afterNS.hasPrefix(expected) else { return false }
        if tail.isEmpty, let firstRest = rest.first, firstRest.isNewline {
            let expectedLen = (expected as NSString).length
            if expectedLen < afterNS.length {
                let next = afterNS.substring(with: afterNS.rangeOfComposedCharacterSequence(at: expectedLen))
                guard next.first?.isNewline == true else { return false }
            }
        }
        return true
    }

    /// The immediate same-line text after a replaced range (up to `limit` UTF-16 units, stopping at a newline or
    /// object replacement character, with quotes and NBSP folded).
    static func writeBoundaryTail(of after: String, limit: Int = 16) -> String {
        let ns = after as NSString
        var end = 0
        while end < ns.length, end < limit {
            let r = ns.rangeOfComposedCharacterSequence(at: end)
            let ch = ns.substring(with: r)
            if ch.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || $0 == "\u{FFFC}" }) { break }
            if end > 0, NSMaxRange(r) > limit { break }
            end = NSMaxRange(r)
        }
        return QuoteFolding.fold(ns.substring(to: end))
    }

    static func isTakeableAnchor(_ s: String) -> Bool {
        !s.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "\u{FFFC}" }
    }

    /// True for a composed character sequence belonging to a space-separated word (Latin, Cyrillic, Greek, digits,
    /// combining marks). Excludes non-spaced scripts (CJK, Thai, etc.) so anchoring never swallows whole sentences.
    static func isSpacedWordUnit(_ s: String) -> Bool {
        var hasAlnum = false
        for u in s.unicodeScalars {
            if CharacterSet.nonBaseCharacters.contains(u) { continue }
            guard CharacterSet.alphanumerics.contains(u) else { return false }
            if isNonSpacedScript(u) { return false }
            hasAlnum = true
        }
        return hasAlnum
    }

    private static func isApostropheUnit(_ s: String) -> Bool {
        s == "'" || s == "\u{2019}"
    }

    private static func isNonSpacedScript(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF,  // Hiragana, Katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,  // CJK Unified Ideographs
             0x0E00...0x0E7F,  // Thai
             0x0E80...0x0EFF,  // Lao
             0x1780...0x17FF,  // Khmer
             0x1000...0x109F:  // Myanmar
            return true
        default:
            return false
        }
    }

    private static func hasSpacedWordStart(original: String, replacement: String) -> Bool {
        func startsWord(_ s: String) -> Bool {
            guard !s.isEmpty else { return false }
            let ns = s as NSString
            return isSpacedWordUnit(ns.substring(with: ns.rangeOfComposedCharacterSequence(at: 0)))
        }
        return startsWord(original) || startsWord(replacement)
    }

    private static func hasSpacedWordEnd(original: String, replacement: String) -> Bool {
        func endsWord(_ s: String) -> Bool {
            let ns = s as NSString
            guard ns.length > 0 else { return false }
            return isSpacedWordUnit(ns.substring(with: ns.rangeOfComposedCharacterSequence(at: ns.length - 1)))
        }
        return endsWord(original) || endsWord(replacement)
    }

    /// The immediate composed character (or full spaced word) ending at `index` in `ns`.
    /// When `requireWord` is true, returns an empty range unless `index` sits inside a spaced word.
    static func anchorSpanLeft(before index: Int, in ns: NSString, requireWord: Bool) -> NSRange {
        guard index > 0 else { return NSRange(location: index, length: 0) }
        let first = ns.rangeOfComposedCharacterSequence(at: index - 1)
        let firstStr = ns.substring(with: first)
        guard isTakeableAnchor(firstStr) else { return NSRange(location: index, length: 0) }
        var lo: Int
        if isSpacedWordUnit(firstStr) {
            lo = first.location
        } else if requireWord, isApostropheUnit(firstStr), first.location > 0 {
            let beforeApos = ns.rangeOfComposedCharacterSequence(at: first.location - 1)
            guard isSpacedWordUnit(ns.substring(with: beforeApos)) else { return NSRange(location: index, length: 0) }
            lo = beforeApos.location
        } else {
            return requireWord ? NSRange(location: index, length: 0) : first
        }
        while lo > 0, index - lo < maxAnchorExpansion {
            let prev = ns.rangeOfComposedCharacterSequence(at: lo - 1)
            let prevStr = ns.substring(with: prev)
            if isSpacedWordUnit(prevStr) {
                guard index - prev.location <= maxAnchorExpansion else { break }
                lo = prev.location
            } else if isApostropheUnit(prevStr), prev.location > 0 {
                let beforeApos = ns.rangeOfComposedCharacterSequence(at: prev.location - 1)
                guard isSpacedWordUnit(ns.substring(with: beforeApos)),
                      index - beforeApos.location <= maxAnchorExpansion else { break }
                lo = beforeApos.location
            } else {
                break
            }
        }
        return NSRange(location: lo, length: index - lo)
    }

    /// The immediate composed character (or full spaced word) starting at `index` in `ns`.
    /// When `requireWord` is true, returns an empty range unless `index` sits inside a spaced word.
    static func anchorSpanRight(from index: Int, in ns: NSString, requireWord: Bool) -> NSRange {
        guard index < ns.length else { return NSRange(location: index, length: 0) }
        let first = ns.rangeOfComposedCharacterSequence(at: index)
        let firstStr = ns.substring(with: first)
        guard isTakeableAnchor(firstStr) else { return NSRange(location: index, length: 0) }
        var hi: Int
        if isSpacedWordUnit(firstStr) {
            hi = NSMaxRange(first)
        } else if requireWord, isApostropheUnit(firstStr), NSMaxRange(first) < ns.length {
            let afterApos = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(first))
            guard isSpacedWordUnit(ns.substring(with: afterApos)) else { return NSRange(location: index, length: 0) }
            hi = NSMaxRange(afterApos)
        } else {
            return requireWord ? NSRange(location: index, length: 0) : first
        }
        while hi < ns.length, hi - index < maxAnchorExpansion {
            let next = ns.rangeOfComposedCharacterSequence(at: hi)
            let nextStr = ns.substring(with: next)
            if isSpacedWordUnit(nextStr) {
                guard NSMaxRange(next) - index <= maxAnchorExpansion else { break }
                hi = NSMaxRange(next)
            } else if isApostropheUnit(nextStr), NSMaxRange(next) < ns.length {
                let afterApos = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(next))
                guard isSpacedWordUnit(ns.substring(with: afterApos)),
                      NSMaxRange(afterApos) - index <= maxAnchorExpansion else { break }
                hi = NSMaxRange(afterApos)
            } else {
                break
            }
        }
        return NSRange(location: index, length: hi - index)
    }
}

/// A display segment for showing the diff.
public enum Segment: Equatable, Sendable {
    case same(String)
    case removed(String)
    case added(String)
}

public enum Diff {
    struct Token {
        let text: String
        let range: NSRange  // UTF-16
    }

    /// Words (letters with their combining marks, digits, apostrophes), whitespace runs, and single other
    /// characters. Combining marks belong to their word, so a decomposed "é" (e + U+0301, as some apps give it)
    /// stays inside "café"; tokens compare as Swift strings, by canonical equivalence, so a composed "é" in the
    /// model's reply is the same word.
    private static let tokenRegex = try! NSRegularExpression(
        pattern: "[\\p{L}\\p{M}\\p{N}'’_-]+|\\s+|.",
        options: [.dotMatchesLineSeparators]
    )

    static func tokenize(_ s: String) -> [Token] {
        let ns = s as NSString
        return tokenRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)).map {
            Token(text: ns.substring(with: $0.range), range: $0.range)
        }
    }

    enum Op { case same(Int, Int), del(Int), ins(Int) }

    /// LCS alignment over tokens. `ignoringCase`: tokens that differ only in case count as the same.
    static func align(_ a: [Token], _ b: [Token], ignoringCase: Bool = false) -> [Op] {
        align(a, b, key: ignoringCase ? { $0.lowercased() } : { $0 })
    }

    /// LCS alignment over tokens compared by `key`: tokens with the same key count as the same.
    static func align(_ a: [Token], _ b: [Token], key: (String) -> String) -> [Op] {
        let n = a.count, m = b.count
        let ka = a.map { key($0.text) }
        let kb = b.map { key($0.text) }
        var lcs = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = ka[i] == kb[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }
        var ops: [Op] = []
        var i = 0, j = 0
        while i < n && j < m {
            if ka[i] == kb[j] { ops.append(.same(i, j)); i += 1; j += 1 }
            else if lcs[i + 1][j] >= lcs[i][j + 1] { ops.append(.del(i)); i += 1 }
            else { ops.append(.ins(j)); j += 1 }
        }
        while i < n { ops.append(.del(i)); i += 1 }
        while j < m { ops.append(.ins(j)); j += 1 }
        return ops
    }

    /// Edits that turn `original` into `corrected`. Changes separated only by a single
    /// whitespace token are merged into one edit, so "We was" → "We were" stays readable.
    /// `merge: false` keeps every change separate (used to classify the parts of a merged edit).
    public static func edits(from original: String, to corrected: String, merge: Bool = true) -> [Edit] {
        let a = tokenize(original), b = tokenize(corrected)
        let ops = align(a, b)
        let ns = original as NSString

        // Collect raw hunks as (start index in a, end index in a (exclusive), inserted b tokens).
        struct Hunk { var aStart: Int; var aEnd: Int; var bText: String }
        var hunks: [Hunk] = []
        var cur: Hunk?
        var aPos = 0
        for op in ops {
            switch op {
            case .same(let i, _):
                if let h = cur { hunks.append(h); cur = nil }
                aPos = i + 1
            case .del(let i):
                if cur == nil { cur = Hunk(aStart: i, aEnd: i, bText: "") }
                cur!.aEnd = i + 1
                aPos = i + 1
            case .ins(let j):
                if cur == nil { cur = Hunk(aStart: aPos, aEnd: aPos, bText: "") }
                cur!.bText += b[j].text
            }
        }
        if let h = cur { hunks.append(h) }

        // Merge hunks separated by exactly one whitespace token.
        var merged: [Hunk] = []
        for h in hunks {
            if merge, var last = merged.last, h.aStart == last.aEnd + 1,
               a[last.aEnd].text.allSatisfy(\.isWhitespace) {
                last.bText += a[last.aEnd].text + h.bText
                last.aEnd = h.aEnd
                merged[merged.count - 1] = last
            } else {
                merged.append(h)
            }
        }

        return merged.map { h in
            let loc: Int
            if h.aStart < a.count { loc = a[h.aStart].range.location } else { loc = ns.length }
            let end = h.aEnd > h.aStart ? NSMaxRange(a[h.aEnd - 1].range) : loc
            let range = NSRange(location: loc, length: end - loc)
            return Edit(range: range, original: ns.substring(with: range), replacement: h.bText)
        }
    }

    /// Display segments for `original` with `edits` applied (edits must be sorted, non-overlapping).
    public static func segments(original: String, edits: [Edit]) -> [Segment] {
        let ns = original as NSString
        var out: [Segment] = []
        var pos = 0
        for e in edits.sorted(by: { $0.range.location < $1.range.location }) {
            if e.range.location > pos {
                out.append(.same(ns.substring(with: NSRange(location: pos, length: e.range.location - pos))))
            }
            if !e.original.isEmpty { out.append(.removed(e.original)) }
            if !e.replacement.isEmpty { out.append(.added(e.replacement)) }
            pos = NSMaxRange(e.range)
        }
        if pos < ns.length { out.append(.same(ns.substring(from: pos))) }
        return out
    }

    /// Applies edits to a string (for tests and previews).
    public static func apply(_ edits: [Edit], to text: String) -> String {
        let ms = NSMutableString(string: text)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            ms.replaceCharacters(in: e.range, with: e.replacement)
        }
        return ms as String
    }
}
