import Foundation

public enum FixStatus: Sendable, Equatable {
    case pending, applied, skipped
}

/// One proposed fix in a check session.
///
/// `edit.range` is always relative to the session's *current* text (`FixList.text`), in UTF-16.
/// For a pending or skipped fix it covers `edit.original`; for an applied fix it starts where
/// `edit.replacement` now sits (see `currentRange`).
public struct Fix: Equatable, Sendable {
    public var edit: Edit
    public var category: FixCategory
    public var reason: String
    public var status: FixStatus
    /// Which checker found it: the proofreading pipeline, or dual mode's cloud review (`AdvancedCheck`).
    public var source: FixSource
    /// Stable id of the check that produced it (`proofread`, `dual-review`, `style-guide`, …).
    public var checkID: String
    /// Rule/model item id when the producer has one (for diagnostics and per-rule evaluation).
    public var ruleID: String?
    public var severity: FixSeverity
    /// Producer score in 0...1. Deterministic rules are 1; LLM values are a ranking signal, not a probability.
    public var confidence: Double
    /// Other replacements proposed for the same span. The first alternative is still a candidate, not an applied fix.
    public var alternatives: [String]
    /// False for subjective/high-risk rewrites that should require an explicit per-fix choice.
    public var canAutoApply: Bool
    /// True when the fix came from a remote/private LLM rather than an on-device deterministic rule or base pipeline.
    public var isRemote: Bool
    /// True for explicit user-authored rules (Style Guide or high-priority custom rules) that outrank model guesses.
    public var isUserRule: Bool
    /// Explicit producer priority used for tie-breaking within the same `ConflictArbiter.Tier`.
    public var priority: Int

    public init(edit: Edit, category: FixCategory, reason: String, status: FixStatus = .pending,
                source: FixSource = .local, checkID: String = "", ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.edit = edit
        self.category = category
        self.reason = reason
        self.status = status
        self.source = source
        self.checkID = checkID
        self.ruleID = ruleID
        self.severity = severity ?? FixSeverity.defaultSeverity(for: category)
        self.confidence = min(1, max(0, confidence))
        self.alternatives = alternatives
        self.canAutoApply = canAutoApply
        self.isRemote = isRemote
        self.isUserRule = isUserRule
        self.priority = priority
    }

    /// The UTF-16 range this fix occupies in the current text: the original while pending or
    /// skipped, the replacement once applied (for the applied-word flash).
    public var currentRange: NSRange {
        status == .applied
            ? NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
            : edit.range
    }
}

/// Where a fix comes from. A cloud-review fix (`advanced`) is kept across ordinary pipeline passes unless a later
/// local correction overlaps it; otherwise only the next cloud review or a text change replaces it.
public enum FixSource: Sendable, Equatable {
    case local, advanced
    /// A check of `GrammarChecks` other than the pipeline and the dual review (rules, tone, fluency, style guide).
    /// Kept by the pipeline's passes like a review fix; only the next run of the checks replaces it.
    case checks
}

/// A fix from a review or a check, before it joins a `FixList` (`FixList.mergeReview`).
public struct ReviewFix: Equatable, Sendable {
    public var edit: Edit
    public var category: FixCategory
    public var reason: String
    public var checkID: String
    public var ruleID: String?
    public var severity: FixSeverity
    public var confidence: Double
    public var alternatives: [String]
    public var canAutoApply: Bool
    public var isRemote: Bool
    public var isUserRule: Bool
    public var priority: Int

    public init(edit: Edit, category: FixCategory, reason: String, checkID: String = "", ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.edit = edit
        self.category = category
        self.reason = reason
        self.checkID = checkID
        self.ruleID = ruleID
        self.severity = severity ?? FixSeverity.defaultSeverity(for: category)
        self.confidence = min(1, max(0, confidence))
        self.alternatives = alternatives
        self.canAutoApply = canAutoApply
        self.isRemote = isRemote
        self.isUserRule = isUserRule
        self.priority = priority
    }
}

/// The fixes of one check, in reading order, applied in any order (design_code.md §5.1).
///
/// The list only tracks state. The app writes each fix to the field (`AX.replace`) and calls
/// `applyOne(at:)` when the write succeeded, so the model always matches what is in the field.
/// Applying a fix shifts the ranges of every later fix by `replacement.utf16.count − range.length`;
/// earlier fixes never move.
public struct FixList: Equatable, Sendable {
    /// The checked text with every applied fix written in.
    public private(set) var text: String
    /// Reading order. Ranges are relative to `text`.
    public private(set) var fixes: [Fix]
    /// Index into `fixes` of the fix the popup or island shows. Always a pending fix; nil when none is left.
    public private(set) var current: Int?

    /// Builds the list from diff edits against `text`. Edits are sorted; an edit that overlaps the
    /// one before it, lies outside the text, or whose `original` doesn't match the text at its range
    /// is dropped, so nothing unverified is ever offered.
    public init(text: String, edits: [Edit]) {
        self.text = text
        let ns = text as NSString
        var kept: [Fix] = []
        var lastEnd = 0
        for e in edits.sorted(by: { $0.range.location < $1.range.location }) {
            guard e.range.location >= lastEnd, NSMaxRange(e.range) <= ns.length,
                  ns.substring(with: e.range) == e.original,
                  e.original != e.replacement else { continue }
            // Two insertions at the same point would be ambiguous; keep the first.
            if let prev = kept.last, e.range.length == 0, prev.edit.range.length == 0,
               prev.edit.range.location == e.range.location { continue }
            let cat = FixClassifier.classify(e, in: text)
            kept.append(Fix(edit: e, category: cat, reason: FixClassifier.reason(for: e, category: cat, in: text),
                            checkID: "proofread"))
            lastEnd = NSMaxRange(e.range)
        }
        fixes = kept
        current = kept.isEmpty ? nil : 0
    }

    // MARK: - Counts

    public var pendingIndices: [Int] { fixes.indices.filter { fixes[$0].status == .pending } }
    public var pendingCount: Int { fixes.lazy.filter { $0.status == .pending }.count }
    /// Pending fixes safe for a bulk "apply all". Subjective/high-risk rewrites stay individually confirmable.
    public var autoApplicableIndices: [Int] {
        fixes.indices.filter { fixes[$0].status == .pending && fixes[$0].canAutoApply }
    }
    /// Applied in this session, including fixes that later left the list (`textEdited`, `update`).
    public var appliedCount: Int { retiredApplied + fixes.lazy.filter { $0.status == .applied }.count }
    /// Skipped in this session, including fixes that later left the list.
    public var skippedCount: Int { retiredSkipped + fixes.lazy.filter { $0.status == .skipped }.count }
    /// Applied and skipped fixes no longer in `fixes`, counted for the done line.
    private var retiredApplied = 0
    private var retiredSkipped = 0
    public var isEmpty: Bool { fixes.isEmpty }
    /// No pending fix is left (the session goes to `done`).
    public var isDone: Bool { current == nil }
    public var currentFix: Fix? { current.map { fixes[$0] } }

    /// 1-based position of fix `index` among the pending fixes: the n in "n of N". Nil if not pending.
    public func pendingPosition(of index: Int) -> Int? {
        guard fixes.indices.contains(index), fixes[index].status == .pending else { return nil }
        return fixes[..<index].lazy.filter { $0.status == .pending }.count + 1
    }

    /// "n of N" for the current fix, or nil when none is pending.
    public var currentPosition: (n: Int, total: Int)? {
        guard let c = current, let n = pendingPosition(of: c) else { return nil }
        return (n, pendingCount)
    }

    // MARK: - Apply and skip

    /// What `text` becomes when fix `index` is applied, without changing the list. Nil if not pending.
    public func textApplying(_ index: Int) -> String? {
        guard fixes.indices.contains(index), fixes[index].status == .pending else { return nil }
        let e = fixes[index].edit
        return (text as NSString).replacingCharacters(in: e.range, with: e.replacement)
    }

    /// Marks fix `index` applied, writes it into `text` and shifts every later fix. Call after the
    /// field write succeeded. Returns the new text, or nil (and changes nothing) if the fix isn't pending.
    @discardableResult
    public mutating func applyOne(at index: Int) -> String? {
        guard let newText = textApplying(index) else { return nil }
        let e = fixes[index].edit
        let delta = e.replacement.utf16.count - e.range.length
        text = newText
        fixes[index].status = .applied
        for i in fixes.indices where i > index {
            fixes[i].edit.range.location += delta
        }
        advance(from: index)
        return newText
    }

    /// Marks fix `index` skipped. Writes nothing; ranges don't move. Returns false if it wasn't pending.
    @discardableResult
    public mutating func skip(at index: Int) -> Bool {
        guard fixes.indices.contains(index), fixes[index].status == .pending else { return false }
        fixes[index].status = .skipped
        advance(from: index)
        return true
    }

    /// Pending fixes in the order Apply all writes them: last to first, so writing one never moves
    /// the range of a fix still to be written.
    public func applyAllOrder() -> [Int] { pendingIndices.reversed() }

    /// Applies every pending fix in `applyAllOrder()` and returns the new text. For tests and
    /// previews; the app writes them one by one so it can stop when the field rejects a write.
    @discardableResult
    public mutating func applyAll() -> String {
        for i in applyAllOrder() { applyOne(at: i) }
        return text
    }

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
            sentences.append(contentsOf: CheckPipeline.sentences(in: ns, range: para))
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
            let merged = Fix(
                edit: mergedEdit,
                category: primary.category,
                reason: reasons.joined(separator: " · "),
                status: .pending,
                source: primary.source,
                checkID: primary.checkID,
                ruleID: primary.ruleID,
                severity: primary.severity,
                confidence: run.map(\.confidence).min() ?? primary.confidence,
                alternatives: compatibleAlternatives,
                canAutoApply: run.allSatisfy(\.canAutoApply),
                isRemote: primary.isRemote,
                isUserRule: primary.isUserRule,
                priority: primary.priority
            )
            result.append(merged)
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

    private static func breaksParagraph(_ gap: String) -> Bool {
        gap.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0 == "\u{FFFC}" }
    }

    // MARK: - Live review (Milestone B)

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
        let sentences = CheckPipeline.sentences(in: ns, range: ns.paragraphRange(for: c))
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

    /// Dual mode: the cloud review of `checked` came back (`AdvancedChecker`). Its fixes join the list as pending:
    /// - When the list's text is still `checked`, the review's earlier pending fixes inside `covered` (ranges in
    ///   `checked`) go first: this review replaces them. When the text changed meanwhile, each fix is found again by
    ///   its quote, which must occur exactly once (else it's left out), and earlier review fixes stay unless a new one
    ///   overlaps them.
    /// - A fix overlapping an applied or skipped fix is left out (that spot is done or ignored).
    /// - A pending local/basic fix is authoritative for its span: an overlapping advanced suggestion is left out,
    ///   so Apple/basic spelling and grammar are never replaced by DeepSeek's higher-level review. Non-overlapping
    ///   advanced fixes join normally. Applied or skipped fixes block both sources.
    /// The current fix stays current if it's still there.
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
                guard let r = AdvancedCheck.uniqueRange(of: a.edit.original, in: ns) else { continue }
                e.range = r
                e.original = ns.substring(with: r)
            }
            guard NSMaxRange(e.range) <= ns.length, ns.substring(with: e.range) == e.original,
                  e.original != e.replacement else { continue }
            incoming.append(Fix(edit: e, category: a.category, reason: a.reason, source: source,
                                checkID: a.checkID, ruleID: a.ruleID, severity: a.severity,
                                confidence: a.confidence, alternatives: a.alternatives,
                                canAutoApply: a.canAutoApply, isRemote: a.isRemote,
                                isUserRule: a.isUserRule, priority: a.priority))
        }
        func inCovered(_ r: NSRange) -> Bool {
            covered.contains { r.location >= $0.location && NSMaxRange(r) <= NSMaxRange($0) }
        }
        let old = current.map { fixes[$0] }
        var kept = fixes.filter { f in
            guard f.status == .pending, f.source == source else { return true }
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
            let beatsAll = overlapping.allSatisfy { ConflictArbiter.shouldReplace(candidate: f, existing: kept[$0]) }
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

    /// The text was rearranged without edits inside what stays: `place` gives each fix's new range in `newText`
    /// (same length), or nil when its text left (it leaves the list). Fixes keep their order and state. Returns
    /// where each kept fix went (old index → new index).
    @discardableResult
    public mutating func relocate(to newText: String, _ place: (NSRange) -> NSRange?) -> [Int: Int] {
        let oldCurrent = current
        var kept: [Fix] = []
        var newIndex: [Int: Int] = [:]
        for (i, var f) in fixes.enumerated() {
            let r = f.currentRange
            guard let to = place(r), to.length == r.length else {
                if f.status == .applied { retiredApplied += 1 }
                if f.status == .skipped { retiredSkipped += 1 }
                continue
            }
            f.edit.range.location = to.location
            newIndex[i] = kept.count
            kept.append(f)
        }
        text = newText
        fixes = kept
        if let oldCurrent { current = newIndex[oldCurrent] ?? nearestPending(to: 0) }
        return newIndex
    }

    /// Carries the list over when the text is a document of paragraphs that are known by identity (one field per
    /// paragraph, `SegmentMap`): `oldIDs` / `newIDs` name each paragraph of `old` (whose text must be `text`) and
    /// `new`; an equal id is the same paragraph. Paragraphs can come and go at any point (an app that lists only
    /// the paragraphs on screen changes them while scrolling).
    ///
    /// A text diff over the whole document can't do this: repeated text lines up with the wrong paragraph, and a
    /// fix would follow it there. Here a fix stays with its paragraph: an edit inside a paragraph that stayed is
    /// one `textEdited` change in that paragraph; a fix in a paragraph that left goes (or is parked, see
    /// `parksDeparted`). Nil, changing nothing, when `old` isn't `text` or the paragraphs that stayed changed
    /// their order.
    @discardableResult
    public mutating func followParagraphs(from old: SegmentMap, ids oldIDs: [Int], to new: SegmentMap,
                                          ids newIDs: [Int]) -> [Int: Int]? {
        guard old.text == text, oldIDs.count == old.segments.count, newIDs.count == new.segments.count else { return nil }
        var newPosition: [Int: Int] = [:]
        for (n, id) in newIDs.enumerated() where newPosition[id] == nil { newPosition[id] = n }
        let pairs = oldIDs.enumerated().compactMap { o, id in newPosition[id].map { (o: o, n: $0) } }
        guard zip(pairs, pairs.dropFirst()).allSatisfy({ $0.n < $1.n }),
              Set(pairs.map(\.n)).count == pairs.count else { return nil }

        var remap = Dictionary(uniqueKeysWithValues: fixes.indices.map { ($0, $0) })
        func then(_ step: [Int: Int]) {
            remap = remap.compactMapValues { step[$0] }
        }
        // Edits inside paragraphs that stayed, the last first, so the ranges of earlier ones hold.
        var working = old
        for (o, n) in pairs.reversed() {
            guard let local = TextChange.between(working.segments[o], new.segments[n]),
                  let at = working.documentRange(segment: o, local.range) else { continue }
            guard let step = textEdited(TextChange(range: at, replacement: local.replacement)) else { return nil }
            then(step)
            working = working.replacing(segment: o, with: new.segments[n])
        }
        // Paragraphs that came or went: each fix moves with its paragraph, or leaves with it.
        var target: [Int: Int] = [:]
        for p in pairs { target[p.o] = p.n }
        if parksDeparted { park(departedFrom: working, staying: target) }
        then(relocate(to: new.text) { r in
            guard let (o, local) = working.local(r), let n = target[o] else { return nil }
            return new.documentRange(segment: n, local)
        })
        if !parked.isEmpty { then(adoptParked(in: new)) }
        return remap
    }

    // MARK: - Fixes of paragraphs that left the screen

    /// The pending fixes of a paragraph that left the screen, kept for when it comes back (ranges local to it).
    struct ParkedParagraph: Equatable, Sendable {
        var text: String
        var fixes: [Fix]
    }

    /// While true, `followParagraphs` keeps the pending fixes of paragraphs that left (instead of dropping them)
    /// and puts them back when a paragraph with exactly the same text, and no other, is in the document again.
    /// For Apply all in an app that lists only the paragraphs near the screen and scrolls to each write (Notion):
    /// a paragraph that leaves and returns is a new element, so identity can't bring its fixes back, but its text
    /// can, as long as no other paragraph has it at the time it is parked and when it returns. Paragraphs that
    /// were never in the window rendered then aren't known, so a later paragraph with the same text could still
    /// take the fixes: the write itself is what stops a wrong one (it checks the original words at the range).
    public var parksDeparted = false
    private(set) var parked: [ParkedParagraph] = []
    /// Pending fixes waiting for their paragraph to come back.
    public var parkedCount: Int { parked.reduce(0) { $0 + $1.fixes.count } }

    /// Forgets the parked fixes and stops parking.
    public mutating func dropParked() {
        parked = []
        parksDeparted = false
    }

    private mutating func park(departedFrom doc: SegmentMap, staying target: [Int: Int]) {
        var groups: [Int: [Fix]] = [:]
        for f in fixes where f.status == .pending {
            guard let (o, local) = doc.local(f.edit.range), target[o] == nil else { continue }
            var fix = f
            fix.edit.range = local
            groups[o, default: []].append(fix)
        }
        for (o, fs) in groups.sorted(by: { $0.key < $1.key }) {
            let text = doc.segments[o]
            // Only a paragraph that is the only one with this text (in the document it left, and among the parked
            // ones) can be told apart when it returns.
            let sameInDocument = doc.segments.lazy.filter { $0 == text }.count
            let clash = parked.contains { $0.text == text }
            if clash { parked.removeAll { $0.text == text } }
            guard sameInDocument == 1, !clash, text.rangeOfCharacter(from: .letters) != nil else { continue }
            parked.append(ParkedParagraph(text: text, fixes: fs))
        }
    }

    /// Puts parked fixes into the paragraphs of `new` that hold exactly their text (once). Returns where each fix
    /// of the list went (old index → new index).
    private mutating func adoptParked(in new: SegmentMap) -> [Int: Int] {
        var added: [Fix] = []
        parked.removeAll { p in
            let at = new.segments.indices.filter { new.segments[$0] == p.text }
            guard at.count == 1 else { return false }
            let ns = new.text as NSString
            for var f in p.fixes {
                f.edit.range.location += new.ranges[at[0]].location
                guard NSMaxRange(f.edit.range) <= ns.length, ns.substring(with: f.edit.range) == f.edit.original else { continue }
                added.append(f)
            }
            return true
        }
        guard !added.isEmpty else { return Dictionary(uniqueKeysWithValues: fixes.indices.map { ($0, $0) }) }
        var step: [Int: Int] = [:]
        var merged: [Fix] = []
        var pending = added.sorted { $0.edit.range.location < $1.edit.range.location }[...]
        for (i, f) in fixes.enumerated() {
            while let a = pending.first, a.edit.range.location < f.edit.range.location {
                merged.append(a)
                pending = pending.dropFirst()
            }
            step[i] = merged.count
            merged.append(f)
        }
        merged.append(contentsOf: pending)
        fixes = merged
        if let c = current { current = step[c] } else { current = merged.firstIndex { $0.status == .pending } }
        return step
    }

    /// The first pending fix at or after `location`, else the last pending fix, else nil.
    private func nearestPending(to location: Int) -> Int? {
        let p = pendingIndices
        return p.first { fixes[$0].edit.range.location >= location } ?? p.last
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

    // MARK: - Navigation

    /// Index of the next pending fix after `index` in reading order, or nil.
    public func next(after index: Int) -> Int? {
        fixes.indices.first { $0 > index && fixes[$0].status == .pending }
    }

    /// Index of the previous pending fix before `index` in reading order, or nil.
    public func previous(before index: Int) -> Int? {
        fixes.indices.last { $0 < index && fixes[$0].status == .pending }
    }

    /// Moves `current` to the next pending fix. Stops at the last one (no wrap). Returns true if it moved.
    @discardableResult
    public mutating func selectNext() -> Bool {
        guard let c = current, let n = next(after: c) else { return false }
        current = n
        return true
    }

    /// Moves `current` to the previous pending fix. Stops at the first one (no wrap). Returns true if it moved.
    @discardableResult
    public mutating func selectPrevious() -> Bool {
        guard let c = current, let p = previous(before: c) else { return false }
        current = p
        return true
    }

    /// Makes fix `index` current (a click on its underline). Returns false if it isn't pending.
    @discardableResult
    public mutating func select(_ index: Int) -> Bool {
        guard fixes.indices.contains(index), fixes[index].status == .pending else { return false }
        current = index
        return true
    }

    /// After fix `index` stops being pending: if it was current, move to the next pending fix in
    /// reading order, else the previous one, else nil (done).
    private mutating func advance(from index: Int) {
        guard let c = current else { return }
        if fixes[c].status == .pending { return }
        current = next(after: index) ?? previous(before: index)
    }
}

// MARK: - Display

/// What a popup shows for one fix: "old → new", trimmed. An empty `new` is a deletion, an empty `old` an insertion.
public struct FixSwap: Equatable, Sendable {
    public var old: String
    public var new: String

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }
}

public enum FixDisplay {
    /// The swap for `edit`, whose range is relative to `text`. When neither side has a letter or digit
    /// (an added comma, a removed full stop), the word the change touches is added to both sides, so an
    /// inserted comma reads "Hello → Hello," instead of "+ ,".
    public static func swap(for edit: Edit, in text: String) -> FixSwap {
        var old = edit.original, new = edit.replacement
        if !hasWordCharacter(old), !hasWordCharacter(new) {
            let ns = text as NSString
            let start = min(max(0, edit.range.location), ns.length)
            let end = min(max(start, NSMaxRange(edit.range)), ns.length)
            let left = String(String(ns.substring(to: start).reversed().prefix(while: isWordCharacter)).reversed())
            if !left.isEmpty {
                old = left + old
                new = left + new
            } else {
                let right = String(ns.substring(from: end).prefix(while: isWordCharacter))
                old += right
                new += right
            }
        }
        let ws = CharacterSet.whitespacesAndNewlines
        return FixSwap(old: old.trimmingCharacters(in: ws), new: new.trimmingCharacters(in: ws))
    }

    /// The UTF-16 range to underline (or flash) for the span `range` of `text`: the span trimmed of
    /// whitespace. When it has no letter or digit (an insertion, an added comma, a removed full stop, an
    /// extra space), the word it touches is included, the one on the left first, like `swap`, so there is
    /// always something visible to click. Empty only when there is no word next to it either.
    public static func markRange(_ range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        let start = min(max(0, range.location), ns.length)
        let end = min(max(start, NSMaxRange(range)), ns.length)
        var lo = start, hi = end
        if !hasWordCharacter(ns.substring(with: NSRange(location: start, length: end - start))) {
            let left = String(String(ns.substring(to: start).reversed().prefix(while: isWordCharacter)).reversed())
            if !left.isEmpty {
                lo = start - left.utf16.count
            } else {
                hi = end + String(ns.substring(from: end).prefix(while: isWordCharacter)).utf16.count
            }
        }
        // Trim whitespace on both sides (whole composed characters, so emoji stay intact).
        let ws = CharacterSet.whitespacesAndNewlines
        func isSpace(_ r: NSRange) -> Bool {
            ns.substring(with: r).unicodeScalars.allSatisfy { ws.contains($0) }
        }
        while lo < hi {
            let r = ns.rangeOfComposedCharacterSequence(at: lo)
            guard isSpace(r) else { break }
            lo = min(hi, NSMaxRange(r))
        }
        while hi > lo {
            let r = ns.rangeOfComposedCharacterSequence(at: hi - 1)
            guard isSpace(r) else { break }
            hi = max(lo, r.location)
        }
        return NSRange(location: lo, length: hi - lo)
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }
    static func hasWordCharacter(_ s: String) -> Bool { s.contains { $0.isLetter || $0.isNumber } }
}

extension FixList {
    /// The swap the popup shows for fix `index`, against the current `text`.
    public func swap(at index: Int) -> FixSwap? {
        guard fixes.indices.contains(index) else { return nil }
        return FixDisplay.swap(for: fixes[index].edit, in: text)
    }

    /// The range of `text` to underline for fix `index`: its original while pending or skipped, its
    /// replacement once applied (for the applied-word flash). See `FixDisplay.markRange`.
    public func markRange(at index: Int) -> NSRange? {
        guard fixes.indices.contains(index) else { return nil }
        return FixDisplay.markRange(fixes[index].currentRange, in: text)
    }
}