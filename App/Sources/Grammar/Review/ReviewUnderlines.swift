import AppKit
import GrammarCore

/// The underlines of a review: asks the field where each fix is and draws the marks there, with the AI-risk sentences
/// behind them. It decides nothing about the review; `ReviewController` says when to measure and what a missing
/// position means.
@MainActor
final class ReviewUnderlines {
    let overlay = UnderlineOverlay()
    private let aiOverlay = AIRiskOverlay()

    struct Layout {
        var marks: [UnderlineMark]
        var clip: CGRect
        /// AX gave bounds for at least one pending fix (on screen or not).
        var anyBounds: Bool
        var probe: (fix: Int, rect: CGRect)?
    }

    /// Asks Accessibility where each pending fix is. Nil when the field's visible frame is unknown or no
    /// pending fix has bounds.
    func measure(_ s: ReviewSession) -> Layout? {
        let surface = s.snapshot.surface
        guard let clip = visiblePart(of: s) else { return nil }
        let visibleRange = surface.visibleCharacterRange()
        var layout = Layout(marks: [], clip: clip, anyBounds: false)
        var skippedOffscreen = false
        for i in s.list.pendingIndices {
            guard let r = fieldRange(markOf: i, in: s) else { continue }
            // A long document can hold hundreds of pending fixes. Ask AX only for the lines that can be on
            // screen; fixes elsewhere stay pending and are measured when they scroll into view.
            if let visibleRange, NSIntersectionRange(r, visibleRange).length == 0 {
                skippedOffscreen = true
                continue
            }
            guard let rects = surface.lineRects(r, in: s.fieldText) else { continue }
            layout.anyBounds = true
            let visible = rects.filter { clip.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            guard !visible.isEmpty else { continue }
            layout.marks.append(UnderlineMark(fix: i, rects: visible, category: s.list.fixes[i].category))
            // A one-line fix's rect is exactly what `AX.bounds` returns for it, so it can be re-measured cheaply.
            if rects.count == 1 { layout.probe = (i, rects[0]) }
        }
        // Some web and Electron fields answer every range with the same rect (the field's, or the caret's).
        // Underlines there would sit on the wrong words, so treat that as no bounds.
        if layout.marks.count > 1, Set(layout.marks.map { NSStringFromRect($0.rects[0]) }).count == 1 {
            Log.write("review: the app gives the same text bounds for every fix; treating as no bounds")
            return nil
        }
        return layout.anyBounds || skippedOffscreen ? layout : nil
    }

    /// The field range (UTF-16) to underline or flash for fix `index`. Nil when there's nothing to mark.
    func fieldRange(markOf index: Int, in s: ReviewSession) -> NSRange? {
        guard let r = s.list.markRange(at: index), r.length > 0 else { return nil }
        return NSRange(location: s.scopeLocation + r.location, length: r.length)
    }

    /// Draws what `measure` found, and the AI-risk sentences.
    func show(_ layout: Layout, of s: ReviewSession) {
        if overlay.stale { logTypingGuess(against: layout.marks) }
        overlay.show(layout.marks, clip: layout.clip)
        showAIRisk(s, clip: layout.clip)
    }

    /// Hides everything until the next `show`: the text moves under it.
    func suspend() {
        overlay.suspend()
        aiOverlay.suspend()
    }

    func hide() {
        overlay.hide()
        aiOverlay.hide()
    }

    /// The part of the field on screen (on one display); nil when unknown.
    func visiblePart(of s: ReviewSession) -> CGRect? {
        (s.snapshot.surface.visibleFrame() ?? s.snapshot.frame).map(Self.onOneDisplay)
    }

    /// Draws the large model's high/medium AI-risk sentence highlights over the target field, clipped to `clip`.
    /// Returns true when at least one AI-risk highlight mark is shown on screen.
    @discardableResult
    func showAIRisk(_ s: ReviewSession, clip: CGRect?) -> Bool {
        guard let rate = s.aiRate, rate.hasHighlights, let clip else {
            aiOverlay.hide()
            return false
        }
        let entries = rate.highlights.map { AIHighlightLayout.Entry(range: $0.range, level: $0.level) }
        guard let result = AIHighlightLayout.marks(entries: entries, in: s.fieldText, offset: s.scopeLocation,
                                                   surface: s.snapshot.surface, clip: clip) else {
            aiOverlay.hide()
            return false
        }
        aiOverlay.show(result.marks, clip: result.clip)
        return true
    }

    /// The field, or the fix measured last, is no longer where it was drawn.
    func hasDrifted(_ s: ReviewSession) -> Bool {
        let surface = s.snapshot.surface
        if let clip = surface.visibleFrame().map(Self.onOneDisplay), overlay.isVisible, !overlay.marks.isEmpty,
           !Self.near(clip, overlay.clip) { return true }
        guard let probe = s.probe, let r = fieldRange(markOf: probe.fix, in: s) else { return false }
        return surface.bounds(r, text: s.fieldText).map { !Self.near($0, probe.rect) } ?? true
    }

    /// After an edit in a live review, until the relayout measures again: the marks of fixes before the edit
    /// stay; a fix after it stays on lines other than the edited one when the edit is small and on one line
    /// (a typed or deleted letter only moves the rest of its own line, unless a word wraps, which the
    /// relayout 50 ms later corrects). A line break or a bigger edit (paste, autocorrect) moves everything
    /// after it, so those marks go until the relayout.
    func keep(after change: TextChange, removed: String, before: FixList, remap: [Int: Int], in s: ReviewSession) {
        let hasBreak = { (t: String) in t.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0 == "\u{FFFC}" } }
        let small = !hasBreak(removed) && !hasBreak(change.replacement)
            && (removed as NSString).length + (change.replacement as NSString).length <= 3
        // The edited line on screen: the character before the caret, in the field's new text.
        let end = s.scopeLocation + change.range.location + (change.replacement as NSString).length
        let line: CGRect? = small && end > 0
            ? s.snapshot.surface.bounds(NSRange(location: end - 1, length: 1), text: s.fieldText)
            : nil
        overlay.retarget(remap) { old, rect in
            guard before.fixes.indices.contains(old) else { return false }
            // Fixes before the edit don't move.
            if NSMaxRange(before.fixes[old].currentRange) <= change.range.location { return true }
            // After it: only lines other than the edited one, and only when that line is known.
            guard let line, line.height > 0 else { return false }
            return !(rect.minY < line.maxY && line.minY < rect.maxY)
        }
    }

    /// Logs when underlines kept on screen while typing (`keep`) turned out to sit somewhere else
    /// once measured: a word wrapped, or the app laid out late. Silent when the guess was right.
    private func logTypingGuess(against measured: [UnderlineMark]) {
        var kept = 0, sideways = 0, lines = 0
        for mark in overlay.marks {
            let now = measured.first { $0.fix == mark.fix }?.rects ?? []
            for r in mark.rects {
                kept += 1
                if now.contains(where: { abs($0.minX - r.minX) < 1 && abs($0.minY - r.minY) < 1 }) { continue }
                if now.contains(where: { abs($0.minY - r.minY) < 1 }) { sideways += 1 } else { lines += 1 }
            }
        }
        if sideways + lines > 0 {
            Log.write("review: \(sideways + lines) of \(kept) underline(s) kept while typing had moved "
                + "(\(sideways) along the line, \(lines) to another line)")
        }
    }

    /// With "Displays have separate Spaces" (the macOS default) a window shows on one display only, so a field
    /// that spans two displays is underlined on the one that holds most of it; hit-testing then matches what
    /// is drawn. Without separate Spaces the overlay can span displays.
    private static func onOneDisplay(_ clip: CGRect) -> CGRect {
        guard NSScreen.screensHaveSeparateSpaces, NSScreen.screens.count > 1 else { return clip }
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        guard let best = NSScreen.screens.max(by: { area($0.frame.intersection(clip)) < area($1.frame.intersection(clip)) }),
              area(best.frame.intersection(clip)) > 0 else { return clip }
        return clip.intersection(best.frame)
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}
