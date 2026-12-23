import Foundation

/// What one pass of `CheckPipeline` looks at, and in which order.
public struct CheckScope: Sendable, Equatable {
    /// The caret (UTF-16). Its paragraph is checked first, and within it the run of changed sentences
    /// around the caret.
    public var cursor: Int?
    /// Only paragraphs touching this range (plus the cursor's) are checked; nil checks all of them.
    public var visible: NSRange?
    /// Most text (UTF-16) one pass looks at, counted by whole paragraphs in check order. The cursor's
    /// paragraph is always included.
    public var maxLength: Int
    /// The check follows typing: a word the caret sits right after may still be half typed ("Li" on the
    /// way to "Like"), so no fix touches it (`wordBeingTyped`). Off for ⌃⌥G and focus checks.
    public var typing: Bool
    /// Runs of code lines in the text are protected (`CodeDetector.blocks`). Off for a selection: what the
    /// user selected is checked as it is.
    public var protectBlocks: Bool

    public init(cursor: Int? = nil, visible: NSRange? = nil, maxLength: Int = 20_000, typing: Bool = false,
                protectBlocks: Bool = true) {
        self.protectBlocks = protectBlocks
        self.cursor = cursor
        self.visible = visible
        self.maxLength = maxLength
        self.typing = typing
    }

    /// Paragraph indices to check, in order: the cursor's paragraph first, then by distance from the cursor
    /// (text order without a cursor), limited by `visible` and `maxLength`.
    func order(_ paragraphs: [NSRange]) -> [Int] {
        func distance(_ r: NSRange, _ c: Int) -> Int {
            c < r.location ? r.location - c : max(0, c - NSMaxRange(r))
        }
        var idx = Array(paragraphs.indices)
        if let c = cursor {
            idx.sort { (distance(paragraphs[$0], c), $0) < (distance(paragraphs[$1], c), $1) }
        }
        let cursorPara = cursor.flatMap { c in idx.first.flatMap { distance(paragraphs[$0], c) == 0 ? $0 : nil } }
        if let v = visible {
            idx = idx.filter { i in
                let r = paragraphs[i]
                return i == cursorPara || (r.location <= NSMaxRange(v) && v.location <= NSMaxRange(r))
            }
        }
        var out: [Int] = [], total = 0
        for i in idx {
            let len = paragraphs[i].length
            if !out.isEmpty, i != cursorPara, len > maxLength - total { break }
            out.append(i)
            total += len
        }
        return out
    }
}

/// What a pass found, so far or in all.
public struct CheckResult: Sendable, Equatable {
    /// Edits relative to the checked text, in text order.
    public var edits: [Edit]
    /// Paragraphs with a part whose model reply was unusable: too different, cut off, or a server error.
    /// Includes rejections remembered from earlier passes. That part gets no fixes; the rest still does.
    public var rejectedChunks: Int
    /// Paragraphs too long to check.
    public var skippedChunks: Int
    /// Paragraphs not sent because their language isn't checked (`CheckOptions.skips`). Such a sentence inside an
    /// English paragraph isn't counted.
    public var foreignChunks: Int = 0
    /// Paragraphs not sent because protected text (code, links) covers all of them.
    public var protectedChunks: Int = 0
    /// Paragraphs left out by `CheckScope.visible` or `CheckScope.maxLength`.
    public var deferredChunks: Int
    /// Model requests made in this pass (0 when everything came from the cache).
    public var requests: Int
    /// False for the partial results passed to `partial` while the pass is still running.
    public var complete: Bool
    /// The paragraphs (trimmed, as `ParagraphSplitter.paragraphs`) this result speaks for, so far: inside them
    /// `edits` is the whole answer; outside them the result says nothing (`FixList.reconcile`).
    public var covered: [NSRange]
    /// Paragraphs the pass will check in all (for "Checking paragraph n of N").
    public var totalChunks: Int
}
