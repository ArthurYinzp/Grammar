import Foundation

extension FixList {
    /// Merges all pending, non-overlapping fixes within the same sentence into a single `Edit`
    /// that preserves intermediate original text and writes the combined replacement in one go.
    /// Applied and skipped fixes are left untouched.
    public mutating func consolidateBySentence() {
        guard pendingCount > 1 else { return }
        let ns = text as NSString
        var sentences: [NSRange] = []
        var pos = 0
        while pos < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: pos, length: 0))
            sentences.append(contentsOf: SentenceSplitter.sentences(in: ns, range: para))
            pos = NSMaxRange(para)
        }
        func sentenceIndex(for range: NSRange) -> Int? {
            sentences.firstIndex { s in
                range.location >= s.location && NSMaxRange(range) <= NSMaxRange(s)
            }
        }
        func hasSentenceBoundary(between prev: Fix, and next: Fix) -> Bool {
            let prevEnd = NSMaxRange(prev.edit.range)
            let nextStart = next.edit.range.location
            guard nextStart >= prevEnd else { return true }
            let gap = ns.substring(with: NSRange(location: prevEnd, length: nextStart - prevEnd))
            if Self.breaksParagraph(gap) { return true }

            let cjkTerminators: Set<Character> = ["。", "！", "？"]
            let asciiTerminators: Set<Character> = [".", "!", "?", "…"]
            let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»", "」", "』"]

            let chars = Array(gap)
            for idx in chars.indices {
                let ch = chars[idx]
                if cjkTerminators.contains(ch) { return true }
                if asciiTerminators.contains(ch) {
                    var j = idx + 1
                    while j < chars.count && closers.contains(chars[j]) { j += 1 }
                    if j < chars.count && chars[j].isWhitespace { return true }
                }
            }
            if let last = prev.edit.original.last {
                if cjkTerminators.contains(last) { return true }
                if asciiTerminators.contains(last) {
                    var j = 0
                    while j < chars.count && closers.contains(chars[j]) { j += 1 }
                    if j < chars.count && chars[j].isWhitespace { return true }
                }
            }
            return false
        }

        let old = current.map { fixes[$0] }
        var result: [Fix] = []
        var run: [Fix] = []
        var runSentence: Int?

        func flush() {
            defer {
                run.removeAll(keepingCapacity: true)
                runSentence = nil
            }
            guard !run.isEmpty else { return }
            if run.count == 1 {
                result.append(run[0])
                return
            }
            let start = run.first!.edit.range.location
            let end = NSMaxRange(run.last!.edit.range)
            let span = NSRange(location: start, length: end - start)
            let original = ns.substring(with: span)
            var replacement = ""
            var cursor = start
            for f in run {
                let e = f.edit
                replacement += ns.substring(with: NSRange(location: cursor, length: e.range.location - cursor))
                replacement += e.replacement
                cursor = NSMaxRange(e.range)
            }
            guard original != replacement else { return }
            let primary = run.max { a, b in
                if a.severity.rank != b.severity.rank { return a.severity.rank < b.severity.rank }
                if a.confidence != b.confidence { return a.confidence < b.confidence }
                return a.edit.range.location > b.edit.range.location
            }!
            var reasons: [String] = []
            for f in run where !f.reason.isEmpty && !reasons.contains(f.reason) {
                reasons.append(f.reason)
            }
            let mergedEdit = Edit(range: span, original: original, replacement: replacement)
            let compatibleAlternatives: [String] = primary.edit == mergedEdit
                ? primary.alternatives.filter { alt in
                    alt != original && alt != replacement && !alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                : []
            var meta = primary.meta
            meta.reason = reasons.joined(separator: " · ")
            meta.confidence = run.map(\.confidence).min() ?? primary.confidence
            meta.alternatives = compatibleAlternatives
            meta.canAutoApply = run.allSatisfy(\.canAutoApply)
            result.append(Fix(edit: mergedEdit, meta: meta, status: .pending, source: primary.source))
        }

        for f in fixes {
            guard f.status == .pending else {
                flush()
                result.append(f)
                continue
            }
            let sIdx = sentenceIndex(for: f.edit.range)
            if let prev = run.last,
               let rSent = runSentence,
               let fSent = sIdx,
               rSent == fSent,
               prev.source == f.source,
               prev.canAutoApply == f.canAutoApply,
               prev.isRemote == f.isRemote,
               prev.isUserRule == f.isUserRule,
               f.edit.range.location >= NSMaxRange(prev.edit.range),
               !hasSentenceBoundary(between: prev, and: f) {
                run.append(f)
            } else {
                flush()
                run = [f]
                runSentence = sIdx
            }
        }
        flush()

        fixes = result
        if let old {
            if let i = fixes.firstIndex(where: { $0.status == .pending && $0.edit == old.edit }) {
                current = i
            } else if let i = fixes.firstIndex(where: { $0.status == .pending && Self.overlaps($0.edit.range, old.edit.range) }) {
                current = i
            } else {
                current = nearestPending(to: old.edit.range.location)
            }
        } else {
            current = fixes.firstIndex { $0.status == .pending }
        }
    }

    // MARK: - Apply all in groups (Optimization A)

    /// Pending fixes written to the field as one write: `range` of `text` holds `original` and becomes
    /// `replacement` (the text between the fixes is copied as it is).
    public struct ApplyGroup: Equatable, Sendable {
        /// Fix indices, in reading order.
        public var indices: [Int]
        public var range: NSRange
        public var original: String
        public var replacement: String
    }

    /// Pending fixes grouped for Apply all, last group first, so writing one group never moves the range of a
    /// group still to be written. Neighbouring pending fixes share a group when the text between them stays in
    /// one paragraph (no line break, no object replacement character), the group's span stays within `maxSpan`
    /// UTF-16 units, and `canJoin` accepts the span (the app proves it's one run of formatting, so a plain-text
    /// write can't drop a link or bold in between). Every other fix is a group of its own.
    public func applyAllGroups(maxSpan: Int = 400, canJoin: (NSRange) -> Bool) -> [ApplyGroup] {
        let ns = text as NSString
        var groups: [[Int]] = []
        for i in pendingIndices {
            if let last = groups.last, let first = last.first {
                let start = fixes[first].edit.range.location
                let prevEnd = NSMaxRange(fixes[last.last!].edit.range)
                let end = NSMaxRange(fixes[i].edit.range)
                let gap = NSRange(location: prevEnd, length: max(0, fixes[i].edit.range.location - prevEnd))
                let span = NSRange(location: start, length: end - start)
                if span.length <= maxSpan, !Self.breaksParagraph(ns.substring(with: gap)), canJoin(span) {
                    groups[groups.count - 1].append(i)
                    continue
                }
            }
            groups.append([i])
        }
        return groups.reversed().map { idx in
            let start = fixes[idx.first!].edit.range.location
            let span = NSRange(location: start, length: NSMaxRange(fixes[idx.last!].edit.range) - start)
            // Front to back, so an insertion right before a replacement keeps its place.
            var replacement = "", pos = start
            for i in idx {
                let e = fixes[i].edit
                replacement += ns.substring(with: NSRange(location: pos, length: e.range.location - pos)) + e.replacement
                pos = NSMaxRange(e.range)
            }
            return ApplyGroup(indices: idx, range: span, original: ns.substring(with: span), replacement: replacement)
        }
    }

    /// Marks every fix of `group` applied (call after the group's write succeeded). Returns the new text, or
    /// nil (changing nothing) when a fix of the group is no longer pending.
    @discardableResult
    public mutating func applyGroup(_ group: ApplyGroup) -> String? {
        guard group.indices.allSatisfy({ fixes.indices.contains($0) && fixes[$0].status == .pending }) else { return nil }
        for i in group.indices.reversed() { applyOne(at: i) }
        return text
    }

    static func breaksParagraph(_ gap: String) -> Bool {
        gap.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0 == "\u{FFFC}" }
    }
}
