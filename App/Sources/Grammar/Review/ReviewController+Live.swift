import AppKit
import GrammarCore

/// Live review: typing updates the review instead of ending it. Fixes follow the text, and edited sentences are
/// checked again after a pause (`CheckScheduler`).
extension ReviewController {
    /// A review over the whole field with underlines (any popup style), or on the automatic card: from now on typing
    /// updates the review.
    func startLive() {
        guard var s = session, s.liveEligible, s.mode == .underlines || s.isQuietCard else { return }
        let id = s.id
        s.live = true
        let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        s.scheduler = CheckScheduler(pipeline: s.pipeline, delay: .milliseconds(power.debounceMilliseconds),
                                     adaptiveDebounce: true,
                                     onPassStart: { [weak self] text in
                                         Task { @MainActor in self?.startLiveEarlyTranslation(for: text, session: id) }
                                     }) { [weak self] update in
            Task { @MainActor in self?.liveResult(update, session: id) }
        }
        session = s
        Log.write("review: live (typing re-checks after a pause)")
        refreshQuietCard()
    }

    private func startLiveEarlyTranslation(for text: String, session id: Int) {
        guard let s = session, s.live, s.id == id, s.list.text == text, liveChecks.allowed(s) else { return }
        liveChecks.startEarlyTranslation(of: s)
    }

    /// Writing, model, or privacy settings changed while a review may be open: stop stale early-cloud work,
    /// end the session if its underlying pipeline/backend is no longer active (e.g. online checks turned off or
    /// cloud model changed), or trigger a fresh live pass with updated options.
    func settingsChanged() {
        liveChecks.cancelEarlyTranslation()
        guard let s = session else { return }
        guard checks.canCheck, checks.isCurrent(s.pipeline) else {
            cancel()
            return
        }
        if s.live {
            requestLiveCheck(s, now: true)
        }
    }

    /// Live review: carries the fixes over to what the field holds now (`FixList.textEdited`) and asks for a
    /// re-check. Returns true when the field had changed: fix indices, underlines and the card changed, so a
    /// caller holding a fix index must stop.
    @discardableResult
    func syncLive() -> Bool {
        runtime.lastSyncCarried = false
        if applying, KeyGuard.shared.isOn, writing { Log.write("review: live sync ran inside a write (nested run loop)") }
        guard var s = session, s.live else { return false }
        // Secure input came on (a password field): read nothing more.
        if secureInputIsOn() {
            Log.write("review: secure input is on; underlines cleared")
            cancel()
            return true
        }
        guard let now = s.snapshot.surface.text(), now != s.list.text else { return false }
        liveChecks.textChanged(to: now)
        runtime.awaitsReview = false
        // Our own write may not have settled yet (Chromium reports the old value for a moment): look again then.
        if let t = s.lastWrite, Date().timeIntervalSince(t) < 0.5 {
            scheduleValueCheck(after: 0.52 - Date().timeIntervalSince(t))
            return false
        }
        // A document of paragraph fields whose paragraphs on screen changed: fixes follow their paragraph.
        let oldLength = (s.list.text as NSString).length
        let openEdit = popup.isVisible ? s.list.currentFix?.edit : nil
        if let remap = s.snapshot.surface.carry(&s.list, to: now) {
            s.fieldText = now
            s.aiRate?.relocate(in: now)
            session = s
            Log.write("review: document moved (\(oldLength) → \((now as NSString).length) UTF-16), "
                + "\(remap.count) fix(es) kept, \(s.list.pendingCount) pending")
            runtime.lastTextMove = Date()
            runtime.restCheckDue = true
            runtime.lastSyncCarried = true
            // The card stays on its fix when the fix survived the move (the relayout puts it under the word, or
            // closes it); otherwise it would vanish under the user's click or ⏎.
            if !s.isQuietCard, !popup.isVisible || s.list.currentFix?.edit != openEdit {
                continuation.cardGone("the document moved (" + (s.list.currentFix == nil ? "no fix is current any more"
                    : "the current fix changed") + ")")
                popup.hide()
            }
            overlay.current = nil
            scheduleRelayout(after: 0.05, confirm: true)
            showLivePopup()
            requestLiveCheck(s)
            return true
        }
        guard let change = TextChange.between(s.list.text, now) else { return false }
        let removed = (s.list.text as NSString).substring(with: change.range)
        let before = s.list
        // Changed right after a scroll with no key pressed: the field keeps only the lines near the screen (Obsidian).
        // The surface learns it (`textFollowsScroll`: follow the text before every redraw), and the review is checked
        // again at once: the lines that stayed come from the sentence cache with their fixes in the right place.
        let byScroll = runtime.scrollChanges.isScrollChange(at: Date())
        if byScroll, !s.snapshot.surface.textFollowsScroll {
            s.snapshot.surface.learnTextFollowsScroll()
            Log.write("review: the field's text follows the scroll (it holds only the lines near the screen); "
                + "following it")
        }
        guard let remap = s.list.textEdited(change) else { return false }
        s.aiRate?.textEdited(change)
        s.fieldText = now
        session = s
        Log.write("review: field \(byScroll ? "scrolled" : "edited") at \(change.range.location) "
            + "(\(change.delta >= 0 ? "+" : "")\(change.delta)), \(s.list.pendingCount) pending")
        if byScroll {
            runtime.lastTextMove = Date()
            runtime.restCheckDue = true
            continuation.cardGone("the field's text changed right after a scroll")
            if !s.isQuietCard { popup.hide() }
            overlay.current = nil
            scheduleRelayout(after: 0.05, confirm: true)
            showLivePopup()
            requestLiveCheck(s, now: true)
            return true
        }
        // The indices moved: no card on a fix that moved, and no clicks on the old marks until the redraw.
        continuation.cardGone("the field changed (\(removed.isEmpty ? "insertion" : "edit")), fixes moved")
        if !s.isQuietCard { popup.hide() }
        overlay.current = nil
        if s.mode == .underlines, overlay.alphaValueIsShown {
            // Typing: keep the underlines that can't have moved instead of blinking them all off and on per key.
            underlines.keep(after: change, removed: removed, before: before, remap: remap, in: s)
            scheduleRelayout(after: 0.05, suspend: false)
        } else {
            scheduleRelayout(after: 0.05)
        }
        showLivePopup()
        requestLiveCheck(s, typing: true)
        return true
    }

    /// Island style in a live review: the island follows the current fix, and hides while nothing is pending. So does the
    /// automatic card.
    func showLivePopup() {
        if session?.isQuietCard == true {
            refreshQuietCard()
            return
        }
        guard let s = session, s.live, s.island else { return }
        // An automatic review shows the island only once the user clicked an underline.
        if s.auto, !island.isVisible { return }
        if s.list.pendingCount > 0 { showIsland() } else { island.hide() }
    }

    /// Hands the current text to the scheduler, which checks it after a typing pause.
    /// `typing`: the user edited the field (not our own write, a scroll or a closed popup), so the word right
    /// before the caret may be half typed and gets no fix yet (`CheckPipeline.Scope.typing`).
    /// `now`: check without waiting for a typing pause (after a scroll: the cache answers for the lines that stayed).
    func requestLiveCheck(_ s: ReviewSession, typing: Bool = false, now: Bool = false) {
        guard s.scheduler != nil, liveChecks.allowed(s) else { return }
        let text = s.list.text
        // An automatic review whose field now holds nothing but code: no model call, but the fixes already
        // shown are cleared (every paragraph counts as checked, with no edits). A field with code and prose
        // is checked as usual: its code blocks are protected (`CheckPipeline`).
        if s.auto, CodeDetector.skipsAutomaticCheck(CodeDetector.scan(text), protectTokens: settings.protectTokens) {
            guard var cleared = session, cleared.live, cleared.list.text == text else { return }
            cleared.list.reconcile(edits: [], covered: [NSRange(location: 0, length: (text as NSString).length)])
            session = cleared
            refreshUnderlines()
            showLivePopup()
            return
        }
        liveChecks.request(s, typing: typing, now: now)
    }

    /// A live re-check came back. Applied only when the field still holds the text it checked; the fixes
    /// inside the paragraphs it covered are replaced (`FixList.reconcile`), the others stay.
    func liveResult(_ update: CheckScheduler.Update, session id: Int) {
        guard session?.live == true, session?.id == id else { return }
        if let error = update.error {
            Log.write("live check failed: \(error)")
            return
        }
        guard let result = update.result else { return }
        syncLive()  // typing the watcher hasn't reported yet
        guard var s = session, s.live, s.list.text == update.text else { return }
        let open = popup.isVisible ? s.list.currentFix?.edit : nil
        let unchanged = s.list
        let usable = s.snapshot.surface.writableEdits(checks.userFilter(result.edits, in: update.text),
                                                      in: update.text, scopeLocation: 0)
        s.list.reconcile(edits: usable, covered: result.covered)
        session = s
        // Dual mode's review and the writing checks follow each finished pass; their caches send only the paragraphs
        // that changed.
        if update.done {
            let within = liveChecks.covered(s)
            checks.follow(ChecksController.Pass(text: update.text, within: within,
                                                field: update.text, scopeLocation: 0, surface: s.snapshot.surface),
                          target: .forReview(self, session: id), cloud: liveChecks.takeEarlyTranslation(for: update.text, within: within))
        }
        // Nothing changed and the underlines are up: no redraw (a hide-and-show here was the flicker after a scroll).
        if s.list == unchanged, overlay.alphaValueIsShown, runtime.relayout == nil {
            if update.done {
                Log.write("live check: \(s.list.pendingCount) pending, \(result.requests) request(s), unchanged")
            }
            showLivePopup()
            return
        }
        if update.done {
            Log.write("live check: \(s.list.pendingCount) pending, \(result.requests) request(s)"
                + (result.foreignChunks > 0 ? ", \(result.foreignChunks) non-English paragraph(s)" : ""))
        }
        // The card stays on its fix while the check still has it.
        if let open, !s.isQuietCard, s.list.currentFix?.edit != open { closeCard("the live re-check changed its fix") }
        // Right after a scroll, a field that settles late or whose text follows the scroll still reports its old
        // positions: the check (often all from the cache, so instant) must not draw before they settle. The redraw
        // waits for two measurements that agree, like the one after the scroll itself.
        let surface = s.snapshot.surface
        if runtime.scrollChanges.isScrollChange(at: Date()), surface.settlesLate || surface.textFollowsScroll {
            if runtime.relayout == nil { scheduleRelayout(after: 0.05, confirm: true) }
        } else if runtime.relayout == nil {
            // A pending redraw will draw the new list; refreshing now would cancel one that waits for positions to settle.
            refreshUnderlines()
        }
        showLivePopup()
    }
}
