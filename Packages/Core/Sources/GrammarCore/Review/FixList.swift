import Foundation

/// The fixes of one check, in reading order, applied in any order (design_code.md §5.1).
///
/// The list only tracks state. The app writes each fix to the field (`AX.replace`) and calls
/// `applyOne(at:)` when the write succeeded, so the model always matches what is in the field.
/// Applying a fix shifts the ranges of every later fix by `replacement.utf16.count − range.length`;
/// earlier fixes never move.
///
/// See companion files:
/// - `FixMeta.swift` (`FixMeta`, `Fix`, `ReviewFix`, `FixStatus`, `FixSource`)
/// - `FixList+Consolidate.swift` (`consolidateDependent`, `applyAllGroups`, `applyGroup`)
/// - `FixList+Live.swift` (`textEdited`, `reconcile`, `mergeAdvanced`, `mergeReview`)
/// - `FixList+Paragraphs.swift` (`relocate`, `followParagraphs`, parked paragraphs)
/// - `FixDisplay.swift` (`FixSwap`, `FixDisplay`)
public struct FixList: Equatable, Sendable {
    /// The checked text with every applied fix written in.
    public internal(set) var text: String
    /// Reading order. Ranges are relative to `text`.
    public internal(set) var fixes: [Fix]
    /// Index into `fixes` of the fix the popup or island shows. Always a pending fix; nil when none is left.
    public internal(set) var current: Int?
    /// Applied and skipped fixes no longer in `fixes`, counted for the done line.
    var retiredApplied = 0
    var retiredSkipped = 0
    /// While true, `followParagraphs` parks pending fixes of departed paragraphs and restores them if the
    /// paragraph returns with identical unique text (see `FixList+Paragraphs.swift`).
    public var parksDeparted = false
    var parked: [ParkedParagraph] = []
    /// While true (the current fix is on screen), a late review neither replaces nor drops the current fix.
    public var holdsCurrent = false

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
    /// How many fixes the popup's main button and key apply at once ("Apply all N"); nil when it applies the current one.
    public var applyAllCount: Int? {
        let n = autoApplicableIndices.count
        return n > 1 ? n : nil
    }
    /// Applied in this session, including fixes that later left the list (`textEdited`, `update`).
    public var appliedCount: Int { retiredApplied + fixes.lazy.filter { $0.status == .applied }.count }
    /// Skipped in this session, including fixes that later left the list.
    public var skippedCount: Int { retiredSkipped + fixes.lazy.filter { $0.status == .skipped }.count }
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

    /// Every pending fix, last to first, so writing one never moves the range of a fix still to be written.
    public func applyAllOrder() -> [Int] { pendingIndices.reversed() }

    /// Applies every pending fix in `applyAllOrder()`, also those Apply all leaves for the user, and returns the new
    /// text. For tests and previews; the app writes `applyAllGroups`.
    @discardableResult
    public mutating func applyAll() -> String {
        for i in applyAllOrder() { applyOne(at: i) }
        return text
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

    /// The first pending fix at or after `location`, else the last pending fix, else nil.
    func nearestPending(to location: Int) -> Int? {
        let p = pendingIndices
        return p.first { fixes[$0].edit.range.location >= location } ?? p.last
    }

    /// After fix `index` stops being pending: if it was current, move to the next pending fix in
    /// reading order, else the previous one, else nil (done).
    private mutating func advance(from index: Int) {
        guard let c = current else { return }
        if fixes[c].status == .pending { return }
        current = next(after: index) ?? previous(before: index)
    }
}
