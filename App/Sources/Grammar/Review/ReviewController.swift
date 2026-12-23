import AppKit
import Carbon
import GrammarCore

/// The review of one finished check: owns the session (`ReviewSession`) and decides what happens to it. Its parts keep
/// their own state: `ReviewUnderlines` (measuring and drawing), `FixWriter` (writing), `LiveChecks` (re-checks while
/// typing), `CardContinuation` (the card after an Apply), `ReviewSessionRuntime` (watcher, pending redraws).
///
/// Files: this one (opening, card, navigation, ending), `+Underlines`, `+Live`, `+Apply`. Other types use
/// `ReviewPresenting`; what the review needs from outside comes in through `init` and the `on…` closures.
@MainActor
final class ReviewController: ReviewPresenting {
    let settings: AppSettings
    let messages: MessagePresenter
    let checks: ChecksController
    /// The popup's green update badge (`UpdateController.popupBadge`).
    let updateBadge: () -> UpdateNudge.Badge?

    /// The user dismissed the underlines of this surface (Esc).
    var onDismissed: ((TextSurface) -> Void)?
    /// An automatic review ended while its field may still have focus.
    var onAutomaticEnded: (() -> Void)?
    /// A password field somewhere has the keyboard: nothing is read. Tests answer for themselves.
    var secureInputIsOn: () -> Bool = { IsSecureEventInputEnabled() }
    /// The update badge on a popup was clicked.
    var onUpdate: (() -> Void)?

    let popup: PopupController
    /// The island HUD (popup style `island`, design_code.md §5.6), shared with `MessagePresenter`.
    let island: IslandPanel
    let underlines = ReviewUnderlines()
    var overlay: UnderlineOverlay { underlines.overlay }
    let writer: FixWriter
    let liveChecks: LiveChecks
    let continuation = CardContinuation()

    var session: ReviewSession?
    private var lastID = 0

    /// What watches the field and what waits to be redrawn or looked at again; cleared in one go in `endSession`.
    var runtime = ReviewSessionRuntime()

    /// An apply (single or all) is on the stack: a second one called from inside it is ignored, never nested.
    var applying = false

    /// A write is inside `writeEdit` (only for the log line that shows a nested run loop).
    var writing = false

    private var strayKeysTimer: Timer?

    init(settings: AppSettings, messages: MessagePresenter, checks: ChecksController,
         surfaceHub: ActiveSurfaceHub? = nil, updateBadge: @escaping () -> UpdateNudge.Badge?) {
        self.settings = settings
        self.messages = messages
        self.checks = checks
        writer = FixWriter(surfaceHub: surfaceHub)
        liveChecks = LiveChecks(settings: settings, checks: checks)
        self.updateBadge = updateBadge
        popup = PopupController(settings: settings)
        island = messages.island
        connectPopups()
    }

    deinit { strayKeysTimer?.invalidate() }

    private func startStrayKeysTimer() {
        guard strayKeysTimer == nil else { return }
        // Safety net while a review popup is up: a popup that holds the keyboard when it shouldn't gives it back.
        strayKeysTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseStrayKeys() }
        }
    }

    private func stopStrayKeysTimer() {
        strayKeysTimer?.invalidate()
        strayKeysTimer = nil
    }

    private func connectPopups() {
        popup.onApplyAll = { [weak self] in self?.applyAll() }
        popup.onApplyOne = { [weak self] in self?.applyCurrent() }
        popup.onIgnore = { [weak self] in self?.ignoreCurrent() }
        popup.onMuteRule = { [weak self] in self?.muteCurrentRule() }
        popup.onMuteCategory = { [weak self] in self?.muteCurrentCategoryInApp() }
        popup.onAddToDictionary = { [weak self] in self?.addCurrentWordToDictionary() }
        popup.onPrevious = { [weak self] in self?.moveCurrent(forward: false) }
        popup.onNext = { [weak self] in self?.moveCurrent(forward: true) }
        popup.onSelect = { [weak self] i in self?.jumpTo(i) }
        popup.onClose = { [weak self] in self?.closeCard() }
        popup.onTyped = { [weak self] event in self?.typedWithCardOpen(event) }
        // The green update badge (§8.10 "Popup badge"): the review ends and the update window opens, as from
        // the menu.
        popup.onUpdate = { [weak self] in self?.onUpdate?() }
        island.keys.onApplyAll = { [weak self] in self?.applyAll() }
        island.keys.onApplyOne = { [weak self] in self?.applyCurrent() }
        island.keys.onIgnore = { [weak self] in self?.ignoreCurrent() }
        island.keys.onPrevious = { [weak self] in self?.moveCurrent(forward: false) }
        island.keys.onNext = { [weak self] in self?.moveCurrent(forward: true) }
        island.keys.onClose = { [weak self] in self?.endReview() }
        island.keys.onUpdate = { [weak self] in self?.onUpdate?() }
        // The island stays key through a review; keys it doesn't use (typing, ⌘Z) go on to the target app,
        // whose edit then ends the review as with underlines.
        island.keys.forward = { [weak self] event in
            guard let pid = self?.session?.snapshot.pid else { return }
            event.cgEvent?.postToPid(pid)
        }
        island.setActions(applyAll: { [weak self] in self?.applyAll() },
                          applyOne: { [weak self] in self?.applyCurrent() },
                          skip: { [weak self] in self?.ignoreCurrent() })
    }

    // MARK: For the checks (`ReviewPresenting`)

    /// A popup of the review is on screen.
    var isShowingPopup: Bool { popup.isVisible || island.isVisible }
    var holdsFocus: Bool { popup.isVisible || session?.island == true }

    @discardableResult
    func open(_ s: ReviewSession, live: Bool) -> Int? {
        if session != nil {
            popup.hide()
            island.hide()
            endSession(placeCaret: false, notifyAutomaticEnded: false)
        }
        lastID += 1
        var s = s
        s.id = lastID
        session = s
        startReview(live: live)
        return session?.id
    }

    func merge(into id: Int, why: String, _ change: (inout ReviewSession) -> Void) {
        guard var s = session, s.id == id else { return }
        let open = popup.isVisible ? s.list.currentFix?.edit : nil
        let before = s.list
        let beforeRate = s.aiRate
        change(&s)
        session = s
        guard s.list != before || s.aiRate != beforeRate else { return }
        if s.mode == .underlines {
            if let open, s.list.currentFix?.edit != open { closeCard(why) }
            if runtime.relayout == nil { refreshUnderlines() }
        }
        if s.list != before {
            if s.live {
                showLiveIsland()
            } else if s.island {
                showIsland()
            } else if s.mode == .fallback, popup.isVisible {
                showCard()
            }
        }
    }

    func mergePass(edits: [Edit], covered: [NSRange]) {
        guard var s = session else { return }
        let open = popup.isVisible ? s.list.currentFix?.edit : nil
        let before = s.list
        s.list.reconcile(edits: edits, covered: covered)
        session = s
        if s.mode == .underlines {
            if let open, s.list.currentFix?.edit != open { closeCard("the automatic check changed its fix") }
            if s.list != before, runtime.relayout == nil { refreshUnderlines() }
        } else if s.mode == .fallback, s.list != before, popup.isVisible {
            showCard()
        }
        showLiveIsland()
    }

    func cancel() {
        popup.hide()
        island.hide()
        endSession(placeCaret: false)
    }

    /// Another Space came forward. The panels join every Space (`canJoinAllSpaces`, so they also show over
    /// full-screen apps), so a review would follow the user onto a Space where its field isn't: it ends, as
    /// when another app comes forward.
    func spaceChanged() {
        guard let s = session else { return }
        Log.write("review: the Space changed; underlines cleared")
        if s.list.appliedCount > 0, !s.auto { finish(placeCaret: false) } else { cancel() }
    }

    /// A display was added, removed, moved or changed resolution. Underlines (and a card on a word) are
    /// measured again; the island moves to its screen's new menu bar, or to another screen if its own is gone.
    func screensChanged() {
        island.screensChanged(field: session?.snapshot.frame)
        if session?.mode == .underlines { scheduleRelayout(after: 0.3) }
    }

    // MARK: Opening

    /// Underlines the fixes in the field, or, when the app gives no text bounds, opens the card below the
    /// field on the first fix (§5.3 fallback).
    private func startReview(live: Bool = true) {
        guard var s = session else { return }
        let layout = underlines.measure(s)
        let app = s.snapshot.appLabel
        if s.list.isEmpty, s.aiRate?.hasHighlights == true {
            // Large model found high-risk AI sentences with no spelling/grammar errors: highlight them directly.
            guard underlines.showAIRisk(s, clip: underlines.visiblePart(of: s)) else {
                if s.island { island.hide() }
                endSession(placeCaret: false, notifyAutomaticEnded: false)
                return
            }
            if s.island { island.hide() }
            s.mode = .underlines
            session = s
            watch(s, observeField: true)
            Log.write("review: \(s.aiRate?.highlights.count ?? 0) AI-risk sentence(s) highlighted in \(app)")
            if live { startLive() }
            return
        }
        if s.auto {
            // Underlines when the app exposes text positions. Fields that don't (some Electron/web canvases)
            // still get checked automatically; their first fix opens the fallback card instead of vanishing.
            guard let layout else {
                s.island = false  // without underlines there is nothing to click to bring an island back
                enterFallbackMode(s, log: "review: auto, no text bounds in \(app), card on the first fix")
                return
            }
            enterUnderlineMode(s, layout: layout, live: live,
                               log: "review: auto, \(layout.marks.count) of \(s.list.fixes.count) fix(es) underlined in \(app)")
            return
        }
        if s.island {
            // The island shows the first fix by itself and takes the keys; underlines only when there are bounds.
            if let layout, !layout.marks.isEmpty {
                s.mode = .underlines
                s.probe = layout.probe
                underlines.show(layout, of: s)
                Log.write("review: island, \(layout.marks.count) of \(s.list.fixes.count) fix(es) underlined in \(app)")
                session = s
                if live { startLive() }
                s = session ?? s
            } else {
                s.mode = .fallback
                Log.write("review: island, no text bounds" + (layout == nil ? "" : " on screen") + " in \(app)")
            }
            session = s
            watch(s, observeField: true)
            showIsland(makeKey: true)
            return
        }
        if let layout, !layout.marks.isEmpty {
            enterUnderlineMode(s, layout: layout, live: live,
                               log: "review: \(layout.marks.count) of \(s.list.fixes.count) fix(es) underlined in \(app)")
        } else {
            enterFallbackMode(s, log: "review: no text bounds" + (layout == nil ? "" : " on screen") + " in \(app), card below the field")
        }
    }

    private func enterUnderlineMode(_ s: ReviewSession, layout: ReviewUnderlines.Layout, live: Bool, log: String) {
        var s = s
        s.mode = .underlines
        s.probe = layout.probe
        session = s
        underlines.show(layout, of: s)
        watch(s, observeField: true)
        Log.write(log)
        if live { startLive() }
    }

    private func enterFallbackMode(_ s: ReviewSession, log: String) {
        var s = s
        s.mode = .fallback
        session = s
        watch(s, observeField: false)
        Log.write(log)
        showCard()
    }

    // MARK: Card and island

    /// A click on an underline: make that fix current and open the popup (card or bubble) at the clicked word.
    func openCard(on index: Int, word: CGRect) {
        continuation.stopWaiting()
        guard var s = session, s.list.select(index) else { return }
        session = s
        showCard(word: word)
    }

    /// Shows the popup on the current fix, or finishes the session when no fix is pending. With underlines it
    /// sits under `word` (or the current fix's first underlined line); in the fallback, below the field.
    func showCard(word: CGRect? = nil) {
        guard let s = session else { return }
        guard let i = s.list.current, let pos = s.list.currentPosition, let swap = s.list.swap(at: i) else {
            reviewDone()
            return
        }
        if s.island {
            showIsland()
            return
        }
        let state = ReviewCardBuilder.cardState(for: s, at: i, position: pos, swap: swap,
                                                settings: settings, updateBadge: updateBadge())
        var anchor: CGRect?
        if s.mode == .underlines {
            anchor = word ?? overlay.marks.first(where: { $0.fix == i })?.rects.first
            overlay.current = i
        }
        popup.show(state, field: s.snapshot.frame, word: anchor)
        startStrayKeysTimer()
    }

    /// The card, bubble or island takes ⏎ and the other review keys while it is key. It must be key only while it is
    /// on screen, its review is on, and the review's app is in front; otherwise ⏎ would go to Grammar (and do
    /// nothing) instead of to the app the user is typing in. Anything else is ordered out here, with a log line.
    func releaseStrayKeys() {
        let cardKey = popup.isKey, islandKey = island.isKey
        guard cardKey || islandKey else {
            if session == nil && !popup.isVisible && !island.isVisible { stopStrayKeysTimer() }
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let reviewApp = session?.snapshot.pid
        let stray: String?
        if session == nil { stray = "no review is on" }
        else if (cardKey && !popup.isVisible) || (islandKey && !island.isVisible) { stray = "it is not on screen" }
        else if let front, front != getpid(), front != reviewApp { stray = "another app is in front" }
        else { stray = nil }
        guard let stray else { return }
        Log.write("popup keys: released (\(cardKey ? "card" : "island") held the keyboard but \(stray))")
        popup.hide()
        island.hide(animated: false)
        if session == nil { stopStrayKeysTimer() }
    }

    /// An Apply that found the text changed and had nothing left to write: say so, and show the review again.
    func logDropped(_ what: String) {
        Log.write("\(what): the text changed under the click and no fix is left to write; review refreshed")
    }

    /// Shows the island on the current fix (§5.6) and marks that fix in the underlines. `makeKey` gives it the
    /// review keys (at the start of a review, and after a click on an underline).
    func showIsland(makeKey: Bool = false) {
        guard let s = session else { return }
        guard let i = s.list.current, let pos = s.list.currentPosition, let swap = s.list.swap(at: i) else {
            reviewDone()
            return
        }
        if s.mode == .underlines { overlay.current = i }
        let review = ReviewCardBuilder.islandReview(for: s, at: i, position: pos, swap: swap,
                                                    explainFixes: settings.explainFixes, updateBadge: updateBadge())
        island.showReview(review, field: s.snapshot.frame, makeKey: makeKey)
        startStrayKeysTimer()
    }

    // MARK: Navigation and closing

    /// ← → ↑ ↓: previous or next pending fix (no wrap). The card slides to that word.
    func moveCurrent(forward: Bool) {
        guard var s = session else { return }
        let moved = forward ? s.list.selectNext() : s.list.selectPrevious()
        guard moved else { return }
        session = s
        showCard()
    }

    /// A click on a pending progress dot: that fix becomes current, as if → were pressed until it was
    /// reached. The fixes in between keep their state.
    func jumpTo(_ index: Int) {
        guard var s = session, s.list.current != index, s.list.select(index) else { return }
        session = s
        showCard()
    }

    /// Esc on the card, or a click outside it. With underlines, only the card closes. In the fallback there
    /// are no underlines to come back to, so this ends the review.
    /// `why` names a close the user didn't ask for (logged while an Apply moves the card on, `CardContinuation`).
    func closeCard(_ why: String? = nil) {
        if let why {
            continuation.cardGone(why)
        } else {
            continuation.stopMovingOn()
            continuation.stopWaiting()
        }
        guard let s = session else { popup.hide(); return }
        if s.mode == .underlines {
            popup.hide()
            overlay.current = nil
            if !island.isVisible { stopStrayKeysTimer() }
            return
        }
        if s.list.appliedCount > 0 { finish() } else { cancel() }
    }

    /// A key the card or bubble doesn't use (typing, Backspace, ⌘Z) while it holds the keyboard: the popup closes
    /// and the key goes on to the review's app, so a word can be fixed by hand without Esc first. With underlines
    /// they stay (a live review follows the edit); in the fallback the review ends, as Esc would end it, without
    /// moving the caret. The popup closes on the first key rather than staying key: a ⏎ typed for a new line would
    /// otherwise be Apply all. After the close the app has the keyboard again, so later keys reach it directly.
    func typedWithCardOpen(_ event: NSEvent) {
        guard let s = session else {
            popup.hide()
            return
        }
        if event.type == .keyDown {
            Log.write("review: typing with the card open; card closed, key passed on")
            if s.mode == .underlines {
                closeCard("the user typed")
            } else if s.list.appliedCount > 0 {
                finish(placeCaret: false)
            } else {
                cancel()
            }
        }
        event.cgEvent?.postToPid(s.snapshot.pid)
        // A posted key doesn't reach the field watcher's key monitor: look for the edit here.
        if event.type == .keyDown { scheduleValueCheck(after: 0.15) }
    }

    /// Esc on the island: end the session and clear the underlines (§5.6). After some fixes were applied, the
    /// island shows the done line first.
    func endReview() {
        guard session != nil else { island.hide(); return }
        dismissReview()
    }

    /// The user dismissed the underlines (Esc). The automatic check stays off in this field until focus moves,
    /// or the same underlines would come back at the next pause. The review ends quietly.
    func dismissReview() {
        guard let s = session else { return }
        onDismissed?(s.snapshot.surface)
        Log.write("review: dismissed; no automatic check in this field until focus moves")
        if s.list.appliedCount > 0, !s.auto { finish(placeCaret: false) } else { cancel() }
    }

    /// No fix is pending. A hotkey review (or a fallback auto review with no underlines/live updates) ends
    /// quietly; an automatic underline review stays up quietly (no underlines, no popup) and waits for the next
    /// check, until focus leaves the field.
    func reviewDone() {
        guard let s = session else { return }
        guard s.auto, s.mode == .underlines else {
            finish()
            return
        }
        popup.hide()
        overlay.current = nil
        if s.island { island.hide() }
        refreshUnderlines()
    }

    /// No pending fix left, or the user ended the review after applying some: close the popup/island and end the
    /// session without a completion prompt. `placeCaret` puts the caret after the checked text (§5.7); not when
    /// the user is already typing or dismissed the underlines with Esc.
    func finish(placeCaret: Bool = true) {
        guard let s = session else { return }
        popup.hide()
        if s.island { island.hide() }
        endSession(placeCaret: placeCaret)
    }

    /// Ends the review, and optionally puts the caret after the checked text.
    func endSession(placeCaret: Bool, notifyAutomaticEnded: Bool = true) {
        checks.stopRuns()
        continuation.cardGone("the review ended")
        continuation.reset()
        runtime.reset()
        underlines.hide()
        stopStrayKeysTimer()
        let ended = session
        session = nil
        liveChecks.stop(ended?.scheduler)
        guard let s = ended else { return }
        if placeCaret, s.snapshot.surface.placesCaretAfterReview, s.list.appliedCount > 0,
           let now = s.snapshot.surface.text() {
            let end = s.scopeLocation + (s.list.text as NSString).length
            if end <= (now as NSString).length {
                _ = s.snapshot.surface.select(NSRange(location: end, length: 0), in: now)
            }
        }
        // An automatic review that ended while its field still has focus (a failed write, secure input): the
        // automatic check takes over again. Asynchronous, so a hotkey check that ended it has started first. A
        // finished hotkey review doesn't start a pass by itself; the next edit does.
        if notifyAutomaticEnded, s.auto { DispatchQueue.main.async { [weak self] in self?.onAutomaticEnded?() } }
    }
}
