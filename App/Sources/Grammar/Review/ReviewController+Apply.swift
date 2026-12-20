import AppKit
import GrammarCore

/// Writing fixes into the field: ⇧⏎ (one), ⏎ (all), and the verified write both go through.
extension ReviewController {
    /// Sleeps briefly in small slices without pumping `RunLoop.main` (which could re-enter `cancel()` or `syncLive()`
    /// mid-write while `applying`, `KeyGuard` and `Clipboard` leases are active). Keeps `KeyGuard` alive and stays
    /// responsive to Esc.
    private static func sleepKeepingGuardAlive(until deadline: Date, slice: TimeInterval = 0.02,
                                               stopOnEsc: Bool = false) -> Bool {
        KeyGuard.shared.touch()
        while Date() < deadline {
            if stopOnEsc, KeyGuard.shared.stopRequested { return true }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(remaining, slice))
            KeyGuard.shared.touch()
        }
        return stopOnEsc && KeyGuard.shared.stopRequested
    }

    /// ⇧⏎ / Apply: write the current fix. With underlines the word flashes, the other underlines stay and the card
    /// glides on to the next fix (its content cross-fades); in the fallback the card moves on at once.
    func applyCurrent() {
        guard !applying else { Log.write("apply: ignored, another apply is still running"); return }
        applying = true
        defer { applying = false }
        // The document moved by paragraph since the card was drawn: carry on with the same fix if it survived the
        // move (the write is verified against the text as it is now); never drop the user's click silently.
        let wanted = session?.list.currentFix?.edit
        if syncLive(), !(lastSyncCarried && wanted != nil && session?.list.currentFix?.edit == wanted) {
            logDropped("apply")
            return
        }
        guard var s = session, let i = s.list.current else { return }
        // The card or bubble stays up and glides on to the next fix (§5.4 ⇧⏎). Its word's place before the write is a
        // good first target (fixes keep their indices); once the underlines are back it settles on the real one.
        let cardUp = s.mode == .underlines && !s.island && popup.isVisible
        let moveOn = cardUp && s.snapshot.surface.popupGlidesAfterApply
        // A surface whose text jumps after a write: the card hides and pops in on the next fix once it's underlined.
        let popBack = cardUp && !moveOn
        var anchors: [Int: CGRect] = [:]
        if moveOn {
            for m in overlay.marks where anchors[m.fix] == nil { anchors[m.fix] = m.rects.first }
            let app = NSRunningApplication(processIdentifier: s.snapshot.pid)?.bundleIdentifier ?? "pid \(s.snapshot.pid)"
            moveOnWatch = (Date(), app)
        } else if s.mode == .underlines, !s.island {
            popup.hide()
            overlay.current = nil
        }
        // No underlines while the fix goes in: the text moves under them.
        if s.mode == .underlines { hideUnderlinesNow(suspend: true) }
        // A paste fallback hides the island; it takes the keys back when it had them.
        let islandHadKeys = s.island && island.isKey
        let ok = KeyGuard.shared.holding { Clipboard.shared.holding { write(i, in: &s) } }
        guard ok else {
            moveOnWatch = nil
            if let current = session, current.id == s.id {
                if current.mode == .underlines {
                    refreshUnderlines()
                    if moveOn, !current.island, let cur = current.list.current,
                       current.list.fixes.indices.contains(cur), current.list.fixes[cur].status == .pending,
                       overlay.marks.contains(where: { $0.fix == cur }) {
                        showCard()
                    }
                }
                if current.island, !current.list.isDone { showIsland(makeKey: islandHadKeys) }
            }
            return
        }
        guard session?.id == s.id else { return }
        session = s
        guard s.mode == .underlines else {
            if s.island, !s.list.isDone { showIsland(makeKey: islandHadKeys) } else { showCard() }
            return
        }
        if s.list.isDone {
            moveOnWatch = nil  // nothing to move on to
            reviewDone()
            return
        }
        if popBack { waitToReopenCard(in: s) }
        if moveOn {
            // Never leave the card on the fix just written: a key press now would apply the next one.
            if let next = s.list.current, let anchor = anchors[next] {
                showCard(word: anchor)
            } else {
                closeCard("the next fix had no underline before the write (off screen)")
            }
        }
        // Apps that lay out late (Chromium) report the old positions for a moment: the underlines come back, and
        // the applied word flashes, once the field has settled.
        let applied = s.list.fixes[i].edit
        relayout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshUnderlines()
            guard let s = self.session else { return }
            if s.list.fixes.indices.contains(i), s.list.fixes[i].status == .applied,
               s.list.fixes[i].edit == applied, let r = self.fieldRange(markOf: i, in: s),
               let rects = s.snapshot.surface.lineRects(r, in: s.fieldText) {
                self.overlay.flash(rects)
            }
            // The card settles under the next fix's word as it is now (a short slide when the text moved). A fix
            // with no underline on screen gets no card until the user clicks it.
            if moveOn, self.popup.isVisible, let next = s.list.current, s.list.fixes[next].status == .pending {
                if self.overlay.marks.contains(where: { $0.fix == next }) {
                    self.showCard()
                } else {
                    self.closeCard("the next fix has no underline on screen after the write")
                }
            }
        }
        relayout = work
        // The write above is synchronous. Present the new state on the very next run-loop turn, with no fixed
        // visual delay. Surfaces whose layout settles late still need a short grace before measuring positions;
        // the text itself has already changed.
        let lateLayout = s.snapshot.surface.settlesLate || s.usedPaste
        if lateLayout {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
        // The island moves on to the next fix (§5.6 ⇧⏎).
        if s.island { showIsland(makeKey: islandHadKeys) }
    }

    /// ⏎ / Apply all: write every pending fix from the last to the first, so earlier ranges stay valid.
    /// Neighbouring fixes in one paragraph and one run of formatting go in as one write (`applyAllGroups`,
    /// Optimization A): each write is verified like a single fix, and a long field needs far fewer select +
    /// paste rounds. The review keys are held while it runs (`KeyGuard`); Esc stops it after the current write.
    /// Does not self-trigger a live re-check; only subsequent user typing triggers live recheck.
    func applyAll() {
        guard !applying else { Log.write("apply all: ignored, another apply is still running"); return }
        applying = true
        defer { applying = false }
        // Carried by paragraph: the fixes that are still pending go in (never a silent no-op).
        if syncLive(), !(lastSyncCarried && (session?.list.pendingCount ?? 0) > 0) {
            logDropped("apply all")
            return
        }
        guard var s = session else { return }
        // Before anything slow (grouping asks the app about formatting): a second ⏎ must not reach the app.
        KeyGuard.shared.begin()
        // Paired by construction: whichever way this function leaves, the guard ends (`report` ends it with its log).
        var guardEnded = false
        defer { if !guardEnded { KeyGuard.shared.end(tail: true) } }
        // The user's clipboard goes back once, after the last write, however this function leaves.
        Clipboard.shared.begin()
        defer { Clipboard.shared.end() }
        hideUnderlinesNow(suspend: false)
        let surface = s.snapshot.surface, offset = s.scopeLocation
        func grouped(_ s: ReviewSession) -> [FixList.ApplyGroup] {
            let now = surface.text() ?? s.fieldText
            return s.list.applyAllGroups { span in
                KeyGuard.shared.touch()
                return surface.isOneTextRun(NSRange(location: offset + span.location, length: span.length), text: now)
            }
        }
        var groups = grouped(s)
        let total = groups.reduce(0) { $0 + $1.indices.count }
        let planned = groups.count
        // A surface whose text follows the scroll (LibreOffice scrolls to the text each write selects): before each
        // write the review takes the document as it is now, fixes matched by paragraph, and what's still pending is
        // grouped again. Fixes whose paragraph left the screen leave the list (the next check brings them back).
        let follows = s.live && surface.textFollowsScroll
        // Such a surface also lists only the paragraphs near the screen, and a write scrolls it: a paragraph that
        // leaves and returns is a new element. Its pending fixes wait (`parksDeparted`) and are put back when its
        // exact text is the only one in the document again.
        let parks = follows && surface.recreatesOffscreenParagraphs
        if parks { s.list.parksDeparted = true }
        let started = Date()
        var written = 0, followed = 0, skipped = 0, stopped = false
        func report(_ outcome: String) {
            guardEnded = true
            let held = KeyGuard.shared.end(tail: true)
            Log.write("apply all: \(written) of \(planned) write(s) for \(total) fix(es), "
                + String(format: "%.1f s", Date().timeIntervalSince(started)) + ", \(outcome)"
                + (followed > 0 ? ", followed the document \(followed) time(s)" : "")
                + (skipped > 0 ? ", \(skipped) skipped" : "")
                + (held > 0 ? ", \(held) key press(es) held" : ""))
        }
        var next = 0
        var settling = 0
        while true {
            if next >= groups.count {
                // Fixes of paragraphs that scrolled out of the rendered window: give the app a moment to render the
                // paragraphs the last write scrolled to, then see whether they are back.
                guard parks, s.list.parkedCount > 0, followed < 50, settling < 6 else { break }
                if KeyGuard.shared.stopRequested { stopped = true; break }
                settling += 1
                if Self.sleepKeepingGuardAlive(until: Date().addingTimeInterval(0.1), slice: 0.02, stopOnEsc: true) {
                    stopped = true
                    break
                }
                if followDocument(&s) == .followed {
                    followed += 1
                    session = s
                    groups = grouped(s)
                    next = 0
                }
                continue
            }
            if KeyGuard.shared.stopRequested { stopped = true; break }
            KeyGuard.shared.touch()
            if follows, followed < 50 {
                switch followDocument(&s) {
                case .same:
                    break
                case .followed:
                    followed += 1
                    session = s
                    groups = grouped(s)
                    next = 0
                    continue
                case .moved:
                    // The rest come back with the next check of the text as it is now.
                    s.list.dropParked()
                    session = s
                    report("stopped: the field's text moved with the scroll")
                    syncLive()
                    return
                }
            }
            switch writeGroup(groups[next], in: &s) {
            case .failed:
                session?.list.dropParked()
                report("stopped by a failed write" + (skipped > 0 ? "; \(skipped) skipped" : ""))
                return
            case .skipped:
                skipped += 1
                let g = groups[next]
                Log.write("apply all: skipped \(g.indices.count) fix(es) at \(g.range.location)+\(g.range.length): "
                    + "the app wouldn't select the range and the paragraph is unchanged")
                for i in g.indices { s.list.skip(at: i) }
            case .written:
                written += 1
            }
            guard session?.id == s.id else {
                report("stopped: the session changed during write")
                return
            }
            next += 1
            session = s
        }
        let left = s.list.parkedCount
        s.list.dropParked()
        session = s
        report((stopped ? "stopped by Esc" : "done")
            + (left > 0 ? "; \(left) fix(es) in paragraphs that never came back on screen" : ""))
        if stopped, !s.list.isDone {
            // The rest come back once the field has settled.
            if s.auto { scheduleRelayout(after: 0.3) } else { finish(placeCaret: false) }
            return
        }
        reviewDone()
    }

    /// Apply all on a surface whose text follows the scroll: when the document no longer holds the review's text,
    /// carries the list over to it by paragraph (`TextSurface.carry`) and returns true. False when nothing changed,
    /// or when the change isn't one the surface can follow by paragraph (then the next write refuses, safely).
    enum Follow { case same, followed, moved }

    /// Apply all on a surface whose text follows the scroll, before each write. `followed`: the document moved and the
    /// list was carried over by paragraph (`TextSurface.carry`). `moved`: the text moved but the surface can't match
    /// fixes to it (a single field such as Obsidian's editor): Apply all must stop rather than write at old offsets.
    func followDocument(_ s: inout ReviewSession) -> Follow {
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
            Log.write("apply all: document changed at \(change.range.location) (\(change.delta >= 0 ? "+" : "")\(change.delta)), "
                + "\(small.pendingCount) pending"
                + (small.parkedCount > 0 ? ", \(small.parkedCount) waiting for their paragraph" : ""))
            return .followed
        }
        s.list = list
        s.fieldText = now
        Log.write("apply all: document moved, \(remap.count) fix(es) kept, \(list.pendingCount) pending"
            + (list.parkedCount > 0 ? ", \(list.parkedCount) waiting for their paragraph" : ""))
        return .followed
    }

    /// Takes the underlines off the screen before a write blocks the main thread: `suspend` keeps them for the
    /// redraw after it (a single fix), otherwise they're dropped (Apply all). The flush puts the change on screen
    /// now; without it the window would only update after the write.
    func hideUnderlinesNow(suspend: Bool) {
        relayout?.cancel()
        relayout = nil
        if suspend { overlay.suspend() } else { overlay.hide() }
        CATransaction.flush()
    }

    /// Writes fix `index` into the field and marks it applied. On failure ends the session with a message.
    func write(_ index: Int, in s: inout ReviewSession) -> Bool {
        let e = s.list.fixes[index].edit
        guard writeEdit(e, in: &s) else { return false }
        s.list.applyOne(at: index)
        afterWrite(e, in: &s, recheck: false)
        return true
    }

    /// Writes one Apply all group (one fix, or several in one paragraph) and marks its fixes applied.
    enum GroupWrite { case written, skipped, failed }

    func writeGroup(_ g: FixList.ApplyGroup, in s: inout ReviewSession) -> GroupWrite {
        let e = Edit(range: g.range, original: g.original, replacement: g.replacement)
        guard writeEdit(e, in: &s, mayLeaveUntouched: true) else {
            // The app refused to select the paragraph's range and left it as it was (`skipsUntouchedFailuresInApplyAll`):
            // the group's fixes stay as they are and the next group goes on.
            if leftUntouched { leftUntouched = false; return .skipped }
            return .failed
        }
        s.list.applyGroup(g)
        afterWrite(e, in: &s, recheck: false)
        return .written
    }


    /// After a write: the field value Grammar now expects.
    func afterWrite(_ e: Edit, in s: inout ReviewSession, recheck: Bool) {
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
            if recheck { requestLiveCheck(s) }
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

    /// Writes `e` (range relative to `s.list.text`) into the field. On failure ends the session with a message,
    /// or in a live review follows the field (the user typed meanwhile).
    func writeEdit(_ e: Edit, in s: inout ReviewSession, mayLeaveUntouched: Bool = false) -> Bool {
        KeyGuard.shared.touch()
        writing = true
        defer { writing = false; KeyGuard.shared.touch() }
        if !s.logged {
            let app = NSRunningApplication(processIdentifier: s.snapshot.pid)?.bundleIdentifier ?? "pid \(s.snapshot.pid)"
            Log.write("session: \(s.list.fixes.count) fix(es) in \(app)")
            s.logged = true
        }
        let range = NSRange(location: s.scopeLocation + e.range.location, length: e.range.length)
        var usedPaste = false
        // A live review's list is the whole text; otherwise the ranges refer to the snapshot plus our writes.
        let expected = s.live ? s.list.text : s.basis
        // No whitespace at the ends of what is written: some apps trim it from a paste (Slack). Same text after.
        let w = Edit(range: range, original: e.original, replacement: e.replacement).anchored(in: expected)
        let ok = s.snapshot.surface.replace(pid: s.snapshot.pid, range: w.range, original: w.original,
                                            replacement: w.replacement, expected: expected,
                                            pasteOnly: s.usedPaste) {
            // The keystroke fallback must reach the field, not a Grammar panel. A panel that was up gets a
            // moment to go; later writes of an apply find nothing up and don't wait.
            usedPaste = true
            KeyGuard.shared.touch()
            if moveOnWatch != nil, popup.isVisible {
                Log.write("apply: the card hides for a paste write (this app takes pastes only); it pops back in")
            }
            let up = NSApp.windows.filter(\.isVisible)
            popup.hide()
            island.hide(animated: false)
            overlay.hide()
            messages.hideToasts()
            Self.waitUntilOffScreen(up.filter { !$0.isVisible }.map(\.windowNumber))
        }
        s.usedPaste = s.usedPaste || usedPaste
        // Apply all on a surface that skips what the app won't select: the paragraph is proven as it was, so the
        // session goes on (the caller skips the group).
        if !ok, mayLeaveUntouched, s.snapshot.surface.skipsUntouchedFailuresInApplyAll,
           s.snapshot.surface.lastWriteLeftFieldUntouched,
           // Quotes folded: earlier writes of this apply may have been curled by the app (Slack).
           let now = s.snapshot.surface.text(), QuoteFolding.fold(now) == QuoteFolding.fold(expected) {
            leftUntouched = true
            return false
        }
        guard ok else {
            // Live review: the user typed meanwhile, so the original wasn't there. Follow the field instead.
            if s.live {
                session = s
                if syncLive() {
                    Log.write("review: the field changed under the fix; fixes carried over")
                    return false
                }
            }
            let a = s.list.appliedCount
            let title = a == 0
                ? String(localized: "This app didn't accept the change, so nothing was replaced.")
                : String(localized: "Applied \(a) of \(a + s.list.pendingCount) fixes, then this app didn't accept the next one.")
            let frame = s.snapshot.frame
            session = s
            popup.hide()
            endSession(placeCaret: false)
            // Neither ⌘V nor the app's Paste menu item reached the field: name the likely cause.
            let detail = AX.lastPasteBlocked
                ? String(localized: "Another app may be catching ⌘V, such as a clipboard manager")
                : String(localized: "Details: menu › Show Grammar Log")
            messages.toast(.error, title, detail: detail, near: frame)
            return false
        }
        return true
    }

    /// Before the paste fallback's keys: waits only until the window server no longer shows the panels just hidden
    /// (`windows`), so ⌘V reaches the app, not a Grammar panel. No extra sleep is added: as soon as they are off
    /// screen, the write proceeds. Nothing was up: no wait.
    static func waitUntilOffScreen(_ windows: [Int]) {
        guard !windows.isEmpty else { return }
        CATransaction.flush()
        let deadline = Date().addingTimeInterval(0.15)
        let ours = Set(windows)
        while Date() < deadline {
            let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? Int }
            if ours.isDisjoint(with: onScreen) { return }
            _ = sleepKeepingGuardAlive(until: min(deadline, Date().addingTimeInterval(0.005)), slice: 0.005)
        }
    }
}