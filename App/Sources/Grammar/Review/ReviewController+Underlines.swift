import AppKit
import GrammarCore

/// Where the fixes are on screen: measuring, drawing and redrawing the underlines, and the watcher events that move
/// them (scroll, resize, focus, clicks, keys).
extension ReviewController {
    struct UnderlineLayout {
        var marks: [UnderlineMark]
        var clip: CGRect
        /// AX gave bounds for at least one pending fix (on screen or not).
        var anyBounds: Bool
        var probe: (fix: Int, rect: CGRect)?
    }

    /// Asks Accessibility where each pending fix is. Nil when the field's visible frame is unknown or no
    /// pending fix has bounds.
    func underlineLayout(_ s: ReviewSession) -> UnderlineLayout? {
        let surface = s.snapshot.surface
        guard let clip = (surface.visibleFrame() ?? s.snapshot.frame).map(Self.onOneDisplay) else { return nil }
        let visibleRange = surface.visibleCharacterRange()
        var layout = UnderlineLayout(marks: [], clip: clip, anyBounds: false)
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

    /// Recomputes the underlines (after a write, a scroll or a move). When AX can't place any pending fix any
    /// more, the session ends. An open card follows its word, or closes when the word left the screen.
    /// `confirm`: after a scroll in a field that settles late, the underlines show only once two measurements
    /// 0.1 s apart agree (at most 4 measurements; then the last one shows). Chromium and Electron editors report
    /// their pre-scroll positions for a moment, which drew the underlines on the wrong lines first (Obsidian).
    func refreshUnderlines(confirm: Bool = false) {
        relayout?.cancel()
        relayout = nil
        let previous = confirm ? settling : nil
        settling = nil
        guard var s = session, s.mode == .underlines else { return }
        let moving = s.snapshot.surface.settlesLate || s.snapshot.surface.textFollowsScroll
        // A field that is still moving (scrolled or swapped lines in within the quiet time): wait, underlines hidden.
        if confirm, moving {
            let wait = scrollChanges.settleDelay(at: Date(), textMovedAt: lastTextMove)
            if wait > 0 {
                settling = previous
                let work = DispatchWorkItem { [weak self] in self?.refreshUnderlines(confirm: true) }
                relayout = work
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
                return
            }
        }
        guard s.list.pendingCount > 0 else {
            // Keep AI-risk sentence highlights visible even when no grammar/spelling fixes remain.
            let clip = (s.snapshot.surface.visibleFrame() ?? s.snapshot.frame).map(Self.onOneDisplay)
            refreshAIHighlights(s, clip: clip)
            if s.live {
                closeCard("no fix is pending after the write")
                overlay.hide()
            } else if s.aiRate?.hasHighlights == true {
                closeCard("no fix is pending after the write")
                overlay.hide()
            }
            return
        }
        guard let layout = underlineLayout(s) else {
            // An automatic review waits (a scroll or the next edit brings the underlines back) rather than
            // ending and starting a new check with no user action. So does a live review of a surface whose text
            // follows the scroll: its text may have changed under it, and the review follows it first.
            if s.auto || (s.live && s.snapshot.surface.textFollowsScroll) {
                closeCard("the app gave no text positions for the redraw")
                overlay.hide()
                aiOverlay.hide()
                if s.live, s.snapshot.surface.textFollowsScroll { scheduleValueCheck(after: 0.1) }
                return
            }
            Log.write("review: the app stopped giving text bounds; underlines cleared")
            cancel()
            return
        }
        // A field whose text follows the scroll may still be swapping lines in: take its text first (that redraws
        // by itself), so underlines are never placed in text that's already gone.
        if confirm, s.live, s.snapshot.surface.textFollowsScroll, let now = s.snapshot.surface.text(),
           now != s.list.text, syncLive() {
            return
        }
        if confirm, previous?.marks != layout.marks, (previous?.tries ?? 0) < 3 {
            // Not settled yet: measure again; the underlines stay hidden (suspended) meanwhile.
            settling = (layout.marks, (previous?.tries ?? 0) + 1)
            let work = DispatchWorkItem { [weak self] in self?.refreshUnderlines(confirm: true) }
            relayout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (moving ? 0.15 : 0.1), execute: work)
            return
        }
        if confirm, moving, restCheckDue, s.live {
            // Shown at rest: check what is on screen now (mostly from the cache; a result that changes nothing
            // doesn't redraw, see `liveResult`).
            restCheckDue = false
            requestLiveCheck(s)
        }
        s.probe = layout.probe
        session = s
        if overlay.stale { logTypingGuess(against: layout.marks) }
        overlay.show(layout.marks, clip: layout.clip)
        refreshAIHighlights(s, clip: layout.clip)
        if let r = reopenCard, !popup.isVisible, let c = s.list.current,
           let word = layout.marks.first(where: { $0.fix == c })?.rects.first {
            reopenCard = nil
            if Date().timeIntervalSince(r.since) < 3 { showCard(word: word) }
            return
        }
        guard popup.isVisible else { return }
        if let c = s.list.current, let word = layout.marks.first(where: { $0.fix == c })?.rects.first {
            showCard(word: word)
        } else {
            closeCard(s.list.current.map { "its fix (\($0)) has no underline on screen after the redraw, "
                + "\(layout.marks.count) underlined" } ?? "no fix is current after the redraw")
        }
    }

    /// Draws the large model's high/medium AI-risk sentence highlights over the target field, clipped to `clip`.
    /// Returns true when at least one AI-risk highlight mark is shown on screen.
    @discardableResult
    func refreshAIHighlights(_ s: ReviewSession, clip: CGRect?) -> Bool {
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

    /// Redraws the underlines once a scroll, move or write has settled. `suspend` hides them until then
    /// (they'd sit on the wrong words while the text moves).
    func scheduleRelayout(after delay: TimeInterval = 0.15, suspend: Bool = true, confirm: Bool = false) {
        guard session?.mode == .underlines else { return }
        if suspend {
            overlay.suspend()
            aiOverlay.suspend()
        }
        relayout?.cancel()
        settling = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A surface whose text follows the scroll (`TextSurface.textFollowsScroll`): the review takes the new
            // text first, or every underline would be measured in text that's gone. A change redraws by itself.
            if let s = self.session, s.live, s.snapshot.surface.textFollowsScroll, self.syncLive() { return }
            self.refreshUnderlines(confirm: confirm)
        }
        relayout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Starts watching the field and the user's input for this session.
    func watch(_ s: ReviewSession, observeField: Bool) {
        watcher?.stop()
        let w = FieldWatcher(pid: s.snapshot.pid, surface: s.snapshot.surface, observeField: observeField)
        w.onClick = { [weak self] p in self?.handleClick(at: p) }
        w.onKey = { [weak self] code in
            self?.scrollChanges.keyPressed(at: Date())
            self?.handleKey(code)
        }
        w.onMouseMoved = { [weak self] p in
            guard let self, self.session?.mode == .underlines else { return }
            self.overlay.hovered = self.overlay.hit(p)?.fix
        }
        w.onValueChanged = { [weak self] in self?.scheduleValueCheck(after: 0.05) }
        w.onFieldGone = { [weak self] in
            Log.write("review: the field went away; underlines cleared")
            self?.cancel()
        }
        w.onFocusChanged = { [weak self] in
            guard let self, let s = self.session, !s.snapshot.surface.isFocused(pid: s.snapshot.pid) else { return }
            self.focusLeft(s)
        }
        w.onLayoutChanged = { [weak self] in
            self?.scrollChanges.scrolled(at: Date())
            self?.layoutChanged()
        }
        w.onTick = { [weak self] in self?.checkLayoutDrift() }
        watcher = w
    }

    /// Focus is on something outside the review's surface. A surface with a focus grace waits and looks again
    /// (its app reports a window or nothing between two fields, or while Grammar's own card is key); the review ends
    /// when focus lands on another editable field, or the grace runs out with focus still elsewhere.
    func focusLeft(_ s: ReviewSession) {
        let surface = s.snapshot.surface, pid = s.snapshot.pid
        let end = { [weak self] in
            guard let self, let cur = self.session, cur.snapshot.pid == pid, !cur.snapshot.surface.isFocused(pid: pid)
            else { return }
            Log.write("review: focus left the field; underlines cleared")
            self.cancel()
        }
        guard surface.focusGrace > 0 else { end(); return }
        focusGraceWork?.cancel()
        let work = FocusGrace.wait(surface: surface, pid: pid, holding: { [weak self] in
            // Grammar's own card or island is key (the app reports no focus while it is): not a leave.
            self.map { $0.popup.isVisible || $0.session?.island == true } ?? false
        }) { back, _ in if !back { end() } }
        focusGraceWork = work
    }

    /// A scroll, move or resize: redraw the underlines once it settles. An automatic review also asks for a
    /// check, so paragraphs scrolled into view get checked (the scheduler waits for a pause, and paragraphs
    /// already checked come from the cache).
    func layoutChanged() {
        // A field that settles late (Chromium and Electron editors: Obsidian, Notion, Chrome): its underlines come
        // back only once their positions stop moving.
        // So does a field whose text follows the scroll (Obsidian, LibreOffice): its lines are swapped in a moment
        // after the scroll.
        let surface = session?.snapshot.surface
        scheduleRelayout(confirm: surface?.settlesLate == true || surface?.textFollowsScroll == true)
        guard let s = session, s.auto, s.live else { return }
        // Once the scroll settles: per scroll event it would read the field and stop the running pass each time.
        scrollCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollCheck = nil
            if let s = self.session, s.auto, s.live { self.requestLiveCheck(s) }
        }
        scrollCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// A click in another app. With underlines: a click on one opens the card on that fix (or moves it
    /// there), any other click closes the card and keeps the underlines. In the fallback, a click outside the
    /// card closes it and ends the review, as in stage 3. The click still reaches the app and moves its caret.
    func handleClick(at p: CGPoint) {
        if syncLive() { return }
        guard let s = session else { return }
        if s.island {
            // A click on an underline makes that fix the current one. Any other click only takes the keys
            // from the island (the app gets them back); the island stays.
            guard s.mode == .underlines, let hit = overlay.hit(p), var t = session, t.list.select(hit.fix) else { return }
            session = t
            showIsland(makeKey: true)
        } else if s.mode == .underlines, let hit = overlay.hit(p) {
            openCard(on: hit.fix, word: hit.rect)
        } else if s.mode == .fallback || popup.isVisible {
            closeCard()
        }
    }

    /// A key press in the target app (the card is not key). Esc clears the underlines (observed, not
    /// swallowed). Any other key may be typing, so the field is checked for edits.
    func handleKey(_ code: UInt16) {
        guard let s = session, s.watchesEdits, !popup.isVisible else { return }
        if code == 53 {
            dismissReview()
        } else {
            scheduleValueCheck(after: 0.15)
        }
    }

    func scheduleValueCheck(after delay: TimeInterval) {
        guard session?.watchesEdits == true else { return }
        valueCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkFieldUnchanged() }
        valueCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Typing (or any edit Grammar didn't make) ends the session: the fix ranges would be wrong.
    func checkFieldUnchanged() {
        valueCheck = nil
        guard var s = session, s.watchesEdits else { return }
        if secureInputIsOn() {
            Log.write("review: secure input is on; underlines cleared")
            cancel()
            return
        }
        if s.live {
            syncLive()
            return
        }
        guard let now = s.snapshot.surface.text() else { return }
        guard now != s.fieldText else { return }
        // An app that settles its value late after our write (Chromium): take the settled value. A later
        // write still checks the original text is in place before it writes anything.
        if let t = s.lastWrite, Date().timeIntervalSince(t) < 0.5 {
            s.fieldText = now
            session = s
            scheduleRelayout(after: 0.05, suspend: false)
            return
        }
        Log.write("review: the field was edited; underlines cleared")
        if s.list.appliedCount > 0, !s.auto { finish(placeCaret: false) } else { cancel() }
    }

    /// Some apps move text without telling (Chromium reflow, a scroll without a scroll bar). Every tick, the
    /// last underlined fix is measured again; if it moved, the underlines are redrawn.
    func checkLayoutDrift() {
        guard let s = session, s.mode == .underlines, relayout == nil else { return }
        // Its text may have followed a scroll the app didn't announce: take it first (that redraws by itself).
        if s.live, s.snapshot.surface.textFollowsScroll, syncLive() { return }
        let clip = s.snapshot.surface.visibleFrame().map(Self.onOneDisplay)
        var moved = clip != nil && overlay.isVisible && !overlay.marks.isEmpty
            && clip.map { !Self.near($0, overlay.clip) } == true
        if !moved, let probe = s.probe, let r = fieldRange(markOf: probe.fix, in: s) {
            moved = s.snapshot.surface.bounds(r, text: s.fieldText).map { !Self.near($0, probe.rect) } ?? true
        }
        guard moved else { return }
        // Still settling after a scroll (a field that reports positions late): redraw once they agree.
        let surface = s.snapshot.surface
        if scrollChanges.isScrollChange(at: Date()), surface.settlesLate || surface.textFollowsScroll {
            scheduleRelayout(after: 0.05, confirm: true)
        } else {
            refreshUnderlines()
        }
    }

    /// With "Displays have separate Spaces" (the macOS default) a window shows on one display only, so a field
    /// that spans two displays is underlined on the one that holds most of it; hit-testing then matches what
    /// is drawn. Without separate Spaces the overlay can span displays.
    static func onOneDisplay(_ clip: CGRect) -> CGRect {
        guard NSScreen.screensHaveSeparateSpaces, NSScreen.screens.count > 1 else { return clip }
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        guard let best = NSScreen.screens.max(by: { area($0.frame.intersection(clip)) < area($1.frame.intersection(clip)) }),
              area(best.frame.intersection(clip)) > 0 else { return clip }
        return clip.intersection(best.frame)
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}
