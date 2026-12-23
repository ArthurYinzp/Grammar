import Foundation

extension FixList {
    /// The user edited the text: `change` is relative to `text`. Fixes before the change stay and fixes after
    /// it move by `change.delta`. These leave the list (their text or context is no longer what the model saw;
    /// the next check brings back the ones still right):
    /// - every pending fix in a sentence the change touches (a fix can depend on the rest of the sentence:
    ///   "a apple" → "a pear");
    /// - any fix the change touches: overlaps it, or sits right next to it. Typing a space or punctuation
    ///   right after or before a fixed word doesn't touch it; typing a letter there does (the word grew).
    ///   An insertion fix (an added comma) is touched by anything at its point.
    /// Returns where each kept fix went (old index → new index), or nil, changing nothing, when `change`
    /// doesn't fit `text`. Fixes missing from the map left the list.
    @discardableResult
    public mutating func textEdited(_ change: TextChange) -> [Int: Int]? {
        let ns = text as NSString
        guard change.range.location >= 0, NSMaxRange(change.range) <= ns.length else { return nil }
        let c = change.range
        let sentences = SentenceSplitter.sentences(in: ns, range: ns.paragraphRange(for: c))
            .filter { Self.touchesSentence(change, $0) }
        let old = current.map { (index: $0, location: fixes[$0].edit.range.location) }
        var kept: [Fix] = []
        var newIndex: [Int: Int] = [:]
        for (i, var f) in fixes.enumerated() {
            let r = f.currentRange
            let inEditedSentence = f.status == .pending && sentences.contains { Self.overlaps($0, r) }
            if inEditedSentence || Self.touches(change, r) {
                if f.status == .applied { retiredApplied += 1 }
                if f.status == .skipped { retiredSkipped += 1 }
                continue
            }
            if r.location >= NSMaxRange(c) { f.edit.range.location += change.delta }
            newIndex[i] = kept.count
            kept.append(f)
        }
        text = ns.replacingCharacters(in: c, with: change.replacement)
        fixes = kept
        if let old {
            let at = old.location >= NSMaxRange(c) ? old.location + change.delta : old.location
            current = newIndex[old.index] ?? nearestPending(to: at)
        }
        return newIndex
    }

    /// A check of the current `text` (or part of it) came back. Inside the `covered` ranges (the paragraphs
    /// it checked) the list now matches `edits`: a pending fix the check found again stays as it is (status,
    /// `current`), one it didn't find goes, and new edits are added as pending. Outside them nothing changes,
    /// so a partial result never wipes fixes elsewhere. A skipped fix stays, and no edit overlapping it is
    /// offered (the user ignored that spot). Applied fixes in covered paragraphs become counts (their flash
    /// is over). Edits outside `covered` are ignored.
    public mutating func reconcile(edits: [Edit], covered: [NSRange]) {
        func inCovered(_ r: NSRange) -> Bool {
            covered.contains { r.location >= $0.location && NSMaxRange(r) <= NSMaxRange($0) }
        }
        let old = current.map { fixes[$0] }
        var kept: [Fix] = []
        for f in fixes {
            guard inCovered(f.currentRange) else { kept.append(f); continue }
            switch f.status {
            case .applied: retiredApplied += 1
            case .skipped: kept.append(f)
            case .pending: if f.source != .local || edits.contains(f.edit) { kept.append(f) }
            }
        }
        let freshAll = FixList(text: text, edits: edits.filter { inCovered($0.range) }).fixes
        var accepted: [Fix] = []
        for candidate in freshAll {
            let overlapping = kept.indices.filter { Self.overlaps(kept[$0].currentRange, candidate.edit.range) }
            if overlapping.isEmpty {
                accepted.append(candidate)
                continue
            }
            // Only replace overlapping pending fixes when `ConflictArbiter` lets local win
            // (never override user-acted fixes, user rules, or higher-tier deterministic errors).
            let canReplaceAll = overlapping.allSatisfy { idx in
                ConflictArbiter.shouldReplace(candidate: candidate, existing: kept[idx])
            }
            if canReplaceAll {
                kept.removeAll { Self.overlaps($0.currentRange, candidate.edit.range) && $0.status == .pending }
                accepted.append(candidate)
            }
        }
        fixes = (kept + accepted).sorted { $0.edit.range.location < $1.edit.range.location }
        if let old, let i = fixes.firstIndex(where: { $0.status == .pending && $0.edit == old.edit }) {
            current = i
        } else {
            current = nearestPending(to: old?.edit.range.location ?? 0)
        }
    }

    /// Dual mode: the cloud review of `checked` came back (`AdvancedChecker`). Its fixes join the list as pending.
    public mutating func mergeAdvanced(_ advanced: [AdvancedFix], checked: String, covered: [NSRange]) {
        mergeReview(advanced.map {
            ReviewFix(edit: $0.edit, category: $0.kind.category, reason: $0.reason,
                      checkID: "dual-review", ruleID: "advanced:" + $0.kind.rawValue,
                      severity: $0.severity, confidence: $0.confidence,
                      alternatives: $0.alternatives, canAutoApply: $0.canAutoApply,
                      isRemote: true, isUserRule: false, priority: -1)
        },
                    source: .advanced, checked: checked, covered: covered)
    }

    /// `mergeAdvanced` for any source that isn't the pipeline: replaces only the pending fixes of the same `source`.
    /// Conflicts across sources are resolved deterministically by `ConflictArbiter`.
    public mutating func mergeReview(_ review: [ReviewFix], source: FixSource, checked: String, covered: [NSRange]) {
        let ns = text as NSString
        let same = checked == text
        var incoming: [Fix] = []
        let ordered = review.sorted { a, b in
            if a.isUserRule != b.isUserRule { return a.isUserRule }
            if a.severity.rank != b.severity.rank { return a.severity.rank > b.severity.rank }
            if a.priority != b.priority { return a.priority > b.priority }
            if a.confidence != b.confidence { return a.confidence > b.confidence }
            return a.edit.range.location < b.edit.range.location
        }
        for a in ordered {
            var e = a.edit
            if !same {
                guard let r = QuoteLocator.uniqueRange(of: a.edit.original, in: ns) else { continue }
                e.range = r
                e.original = ns.substring(with: r)
            }
            guard NSMaxRange(e.range) <= ns.length, ns.substring(with: e.range) == e.original,
                  e.original != e.replacement else { continue }
            incoming.append(Fix(edit: e, meta: a.meta, status: .pending, source: source))
        }
        func inCovered(_ r: NSRange) -> Bool {
            covered.contains { r.location >= $0.location && NSMaxRange(r) <= NSMaxRange($0) }
        }
        let old = current.map { fixes[$0] }
        let held = holdsCurrent ? old?.edit : nil
        func isHeld(_ f: Fix) -> Bool { f.status == .pending && f.edit == held }
        var kept = fixes.filter { f in
            guard f.status == .pending, f.source == source, !isHeld(f) else { return true }
            return !(same && inCovered(f.edit.range))
        }
        var added: [Fix] = []
        for f in incoming {
            if let dupIndex = added.firstIndex(where: { Self.overlaps($0.edit.range, f.edit.range) }) {
                if added[dupIndex].edit.range == f.edit.range,
                   added[dupIndex].edit.replacement != f.edit.replacement,
                   !added[dupIndex].alternatives.contains(f.edit.replacement),
                   added[dupIndex].alternatives.count < 2 {
                    added[dupIndex].alternatives.append(f.edit.replacement)
                }
                continue
            }
            let overlapping = kept.indices.filter { Self.overlaps(kept[$0].currentRange, f.edit.range) }
            if overlapping.isEmpty {
                added.append(f)
                continue
            }
            let beatsAll = overlapping.allSatisfy { !isHeld(kept[$0]) && ConflictArbiter.shouldReplace(candidate: f, existing: kept[$0]) }
            if beatsAll {
                kept.removeAll { Self.overlaps($0.currentRange, f.edit.range) && $0.status == .pending }
                added.append(f)
            } else if let winner = overlapping.first(where: { kept[$0].status == .pending && kept[$0].edit.range == f.edit.range }),
                      kept[winner].edit.replacement != f.edit.replacement,
                      !kept[winner].alternatives.contains(f.edit.replacement),
                      kept[winner].alternatives.count < 2 {
                kept[winner].alternatives.append(f.edit.replacement)
            }
        }
        fixes = (kept + added).sorted { $0.edit.range.location < $1.edit.range.location }
        if let old, let i = fixes.firstIndex(where: { $0.status == .pending && $0.edit == old.edit }) {
            current = i
        } else if let old, let i = fixes.firstIndex(where: { $0.status == .pending && Self.overlaps($0.edit.range, old.edit.range) }) {
            current = i  // the review's fix that replaced the current one
        } else {
            current = nearestPending(to: old?.edit.range.location ?? 0)
        }
    }

    /// True when `change` touches fix range `r`: overlaps it, or sits right next to it. A pure insertion at the
    /// edge of a fix that spans text only touches it when it continues the word there.
    static func touches(_ change: TextChange, _ r: NSRange) -> Bool {
        let c = change.range
        guard c.location <= NSMaxRange(r), NSMaxRange(c) >= r.location else { return false }
        guard c.length == 0, r.length > 0, !change.replacement.isEmpty else { return true }
        if c.location == NSMaxRange(r) { return change.replacement.first.map(FixDisplay.isWordCharacter) ?? true }
        if c.location == r.location { return change.replacement.last.map(FixDisplay.isWordCharacter) ?? true }
        return true
    }

    /// True when `change` edits sentence `s` (trimmed): overlaps it or sits right next to it, except a pure
    /// insertion that starts a new sentence before it or after it (ends or starts with whitespace).
    static func touchesSentence(_ change: TextChange, _ s: NSRange) -> Bool {
        let c = change.range
        guard c.location <= NSMaxRange(s), NSMaxRange(c) >= s.location else { return false }
        guard c.length == 0, let first = change.replacement.first, let last = change.replacement.last else { return true }
        if c.location == NSMaxRange(s) { return !first.isWhitespace }
        if c.location == s.location { return !last.isWhitespace }
        return true
    }

    /// Ranges share a character, or one is an insertion point inside or at the edge of the other.
    static func overlaps(_ a: NSRange, _ b: NSRange) -> Bool {
        if a.length == 0 || b.length == 0 {
            return a.location <= NSMaxRange(b) && b.location <= NSMaxRange(a)
        }
        return max(a.location, b.location) < min(NSMaxRange(a), NSMaxRange(b))
    }
}
