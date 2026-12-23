import AppKit
import GrammarCore

/// Writes a review's fixes into its field and keeps the session's idea of the field's text in step. It knows nothing
/// of popups or underlines: the review decides what is on screen and what a failure means.
@MainActor
final class FixWriter {
    /// Told about each write, so its delayed AX events aren't treated as typing.
    private weak var surfaceHub: ActiveSurfaceHub?

    init(surfaceHub: ActiveSurfaceHub?) { self.surfaceHub = surfaceHub }

    /// Writes `e` (range relative to `s.list.text`) into the field. `hidePanels` takes Grammar's panels off the screen
    /// for a paste and returns their window numbers.
    func write(_ e: Edit, in s: inout ReviewSession, hidePanels: () -> [Int]) -> WriteOutcome {
        KeyGuard.shared.touch()
        defer { KeyGuard.shared.touch() }
        if !s.logged {
            Log.write("session: \(s.list.fixes.count) fix(es) in \(s.snapshot.appLabel)")
            s.logged = true
        }
        let range = NSRange(location: s.scopeLocation + e.range.location, length: e.range.length)
        let expected = Self.expectedText(s)
        // No whitespace at the ends of what is written: some apps trim it from a paste (Slack). Same text after.
        let w = Edit(range: range, original: e.original, replacement: e.replacement).anchored(in: expected)
        var usedPaste = false
        let outcome = SurfaceWriteCoordinator.write(
            in: s.snapshot.surface, pid: s.snapshot.pid, range: w.range, original: w.original,
            replacement: w.replacement, expected: expected, pasteOnly: s.usedPaste,
            hideWindowsForPaste: {
                usedPaste = true
                return hidePanels()
            })
        s.usedPaste = s.usedPaste || usedPaste
        return outcome
    }

    /// Apply all on a surface that skips what the app won't select: the paragraph is proven as it was and still
    /// focused, so the rest may go in.
    func leftUntouched(_ outcome: WriteOutcome, in s: ReviewSession) -> Bool {
        guard s.snapshot.surface.skipsUntouchedFailuresInApplyAll, outcome.isUntouchedSelectionFailure,
              let now = s.snapshot.surface.text() else { return false }
        // Quotes folded: earlier writes of this apply may have been curled by the app (Slack).
        return QuoteFolding.fold(now) == QuoteFolding.fold(Self.expectedText(s))
    }

    /// A live review's list is the whole text; otherwise the ranges refer to the snapshot plus our writes.
    private static func expectedText(_ s: ReviewSession) -> String { s.live ? s.list.text : s.basis }

    /// After a write: the field value Grammar now expects.
    func record(_ e: Edit, in s: inout ReviewSession) {
        s.lastWrite = Date()
        if s.live {
            // The list is the truth; anything else in the field is diffed against it once the write settled.
            // `basis` (the snapshot's text) is stale here: a document that moved its window since the check has
            // ranges far past the snapshot's end, and patching it threw an Objective-C exception that AppKit
            // swallowed, skipping every `defer` (the apply flag and the key guard stayed on, 2026-11-22).
            s.basis = s.list.text
            s.fieldText = s.list.text
            surfaceHub?.noteOwnWrite(pid: s.snapshot.pid, element: s.snapshot.element,
                                     surface: s.snapshot.surface, expectedText: s.fieldText)
            return
        }
        let range = NSRange(location: s.scopeLocation + e.range.location, length: e.range.length)
        if NSMaxRange(range) <= (s.basis as NSString).length {
            s.basis = (s.basis as NSString).replacingCharacters(in: range, with: e.replacement)
        }
        // What the app now reports, so later edit checks compare against the real value.
        if let now = s.snapshot.surface.text() {
            s.fieldText = now
        } else if NSMaxRange(range) <= (s.fieldText as NSString).length {
            s.fieldText = (s.fieldText as NSString).replacingCharacters(in: range, with: e.replacement)
        }
        surfaceHub?.noteOwnWrite(pid: s.snapshot.pid, element: s.snapshot.element,
                                 surface: s.snapshot.surface, expectedText: s.fieldText)
    }

    /// What the field did since the last write (`follow`).
    enum Follow { case same, followed, moved }

    /// Apply all on a surface whose text follows the scroll, before each write. `followed`: the document moved and the
    /// list was carried over by paragraph (`TextSurface.carry`). `moved`: the text moved but the surface can't match
    /// fixes to it (a single field such as Obsidian's editor): Apply all must stop rather than write at old offsets.
    func follow(_ s: inout ReviewSession) -> Follow {
        guard let now = s.snapshot.surface.text(), now != s.list.text else { return .same }
        var list = s.list
        guard let remap = s.snapshot.surface.carry(&list, to: now) else {
            // Nil also means one small change describes it (the same paragraphs with other text, or one paragraph
            // more or fewer at an edge): the surface says whether Apply all may follow that like a live review does.
            var small = s.list
            guard s.snapshot.surface.followsSmallChangesInApplyAll,
                  let change = TextChange.between(s.list.text, now), small.textEdited(change) != nil else { return .moved }
            s.list = small
            s.fieldText = now
            s.aiRate?.relocate(in: now)
            Log.write("apply all: document changed at \(change.range.location) (\(change.delta >= 0 ? "+" : "")\(change.delta)), "
                + "\(small.pendingCount) pending"
                + (small.parkedCount > 0 ? ", \(small.parkedCount) waiting for their paragraph" : ""))
            return .followed
        }
        s.list = list
        s.fieldText = now
        s.aiRate?.relocate(in: now)
        Log.write("apply all: document moved, \(remap.count) fix(es) kept, \(list.pendingCount) pending"
            + (list.parkedCount > 0 ? ", \(list.parkedCount) waiting for their paragraph" : ""))
        return .followed
    }
}
