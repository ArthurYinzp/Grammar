import AppKit
import Carbon
import GrammarCore

/// The narrow way into the review for the checks that feed it (`CheckCoordinator`, `AutomaticCheck`,
/// `ChecksController`): open it, merge findings into it, end it. Underlines, popups and writes stay inside.
@MainActor
protocol ReviewPresenting: AnyObject {
    /// The review on screen, or nil.
    var session: ReviewSession? { get }
    /// The user may be working in one of the review's popups, so focus missing from the field isn't a leave.
    var holdsFocus: Bool { get }
    /// Shows `s`. Returns its id, or nil when it ended at once. `live`: typing may update it from now on.
    @discardableResult func open(_ s: ReviewSession, live: Bool) -> Int?
    /// Changes the review `id` with late findings and redraws what changed. Nothing happens when that review is over.
    /// `why` names the change in the log when it takes the open card's fix away.
    func merge(into id: Int, why: String, _ change: (inout ReviewSession) -> Void)
    /// The first automatic pass goes on: the fixes of the paragraphs it just covered.
    func mergePass(edits: [Edit], covered: [NSRange])
    /// Typing updates the review from now on, if it is eligible.
    func startLive()
    /// Ends the review without a message. Applied fixes stay in the field.
    func cancel()
}

/// The review of one finished check: owns the fixes (`ReviewSession.list`), the underlines, the card or bubble, the
/// island's review state and the field watcher, and is the only type that writes fixes into a field.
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

    /// Shared surface hub for recording own-write suppression so delayed AX events aren't treated as typing.
    weak var surfaceHub: ActiveSurfaceHub?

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
    let overlay = UnderlineOverlay()

    var session: ReviewSession?
    private var lastID = 0

    /// Field and input watcher of the current review session.
    var watcher: FieldWatcher?
    /// Debounced underline refresh after a scroll, move or write.
    var relayout: DispatchWorkItem?
    /// The pending look at focus after it left a surface that allows a grace (`focusLeft`).
    var focusGraceWork: DispatchWorkItem?
    /// After a scroll in a field that settles late (`TextSurface.settlesLate`): the last measured marks and how
    /// many measurements were taken, until two in a row agree (`refreshUnderlines(confirm:)`).
    var settling: (marks: [UnderlineMark], tries: Int)?
    /// Scrolls and key presses during a review, to tell a text change that came from scrolling (an editor that keeps
    /// only the lines near the screen in its field, such as Obsidian) from one the user typed.
    var scrollChanges = ScrollChangeDetector()
    /// When the review last saw the field's text move with a scroll (`syncLive`): underlines wait until it rests.
    var lastTextMove: Date?
    /// The last `syncLive` that changed the session was a document that moved by paragraph (`carry`), not typing:
    /// the user's fix is still pending, so an Apply that found it must go on instead of being dropped.
    var lastSyncCarried = false
    /// After a scroll moved the text: one more check once it rests, over what is on screen then (the checks during
    /// the scroll saw a visible range that was still changing).
    var restCheckDue = false
    /// Debounced check that the field still holds the reviewed text.
    var valueCheck: DispatchWorkItem?
    /// Debounced check of what a scroll brought on screen (automatic review).
    var scrollCheck: DispatchWorkItem?
    /// Live-review requests to the scheduler, chained so they reach it in typing order.
    var liveChain: Task<Void, Never>?
    /// Parallel Chinese translation review started when a live-review pass begins, adopted on `update.done`.
    var liveEarlyCloud: (text: String, task: Task<AdvancedChecker.Result, Error>)?
    /// Set when ⇧⏎ / Apply moved the card on to the next fix (§5.4). For a few seconds after, a card that goes
    /// without the user asking is logged with the reason (`cardGone`), so an app where the card doesn't move on
    /// shows why in the log.
    var moveOnWatch: (since: Date, app: String)?

    /// ⇧⏎ / Apply on a surface whose card doesn't glide (`popupGlidesAfterApply` off): the card opens again on the
    /// current fix the first time the underlines are drawn with it underlined (`refreshUnderlines`), within 3 s.
    var reopenCard: (id: Int, since: Date, app: String)?

    var reopenID = 0

    /// An apply (single or all) is on the stack: a second one called from inside it is ignored, never nested.
    var applying = false

    /// A write is inside `writeEdit` (only for the log line that shows a nested run loop).
    var writing = false

    /// Set by `writeEdit` when it didn't end the session because the failed write left the field untouched.
    var leftUntouched = false
    private var strayKeysTimer: Timer?

    init(settings: AppSettings, messages: MessagePresenter, checks: ChecksController,
         updateBadge: @escaping () -> UpdateNudge.Badge?) {
        self.settings = settings
        self.messages = messages
        self.checks = checks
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
        change(&s)
        session = s
        guard s.list != before else { return }
        if let open, s.list.currentFix?.edit != open { closeCard(why) }
        if s.mode == .underlines, relayout == nil { refreshUnderlines() }
        if s.live {
            showLiveIsland()
        } else if s.island {
            showIsland()
        } else if s.mode == .fallback, popup.isVisible {
            showCard()
        }
    }

    func mergePass(edits: [Edit], covered: [NSRange]) {
        guard var s = session else { return }
        let open = popup.isVisible ? s.list.currentFix?.edit : nil
        let before = s.list
        s.list.reconcile(edits: edits, covered: covered)
        session = s
        if let open, s.list.currentFix?.edit != open { closeCard("the automatic check changed its fix") }
        if s.list != before, relayout == nil { refreshUnderlines() }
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
        let layout = underlineLayout(s)
        let app = NSRunningApplication(processIdentifier: s.snapshot.pid)?.bundleIdentifier ?? "pid \(s.snapshot.pid)"
        if s.auto {
            // Underlines when the app exposes text positions. Fields that don't (some Electron/web canvases)
            // still get checked automatically; their first fix opens the fallback card instead of vanishing.
            guard let layout else {
                s.island = false  // without underlines there is nothing to click to bring an island back
                s.mode = .fallback
                session = s
                watch(s, observeField: false)
                Log.write("review: auto, no text bounds in \(app), card on the first fix")
                showCard()
                return
            }
            s.mode = .underlines
            s.probe = layout.probe
            session = s
            overlay.show(layout.marks, clip: layout.clip)
            watch(s, observeField: true)
            Log.write("review: auto, \(layout.marks.count) of \(s.list.fixes.count) fix(es) underlined in \(app)")
            if live { startLive() }
            return
        }
        if s.island {
            // The island shows the first fix by itself and takes the keys; underlines only when there are bounds.
            if let layout, !layout.marks.isEmpty {
                s.mode = .underlines
                s.probe = layout.probe
                overlay.show(layout.marks, clip: layout.clip)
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
            s.mode = .underlines
            s.probe = layout.probe
            session = s
            overlay.show(layout.marks, clip: layout.clip)
            watch(s, observeField: true)
            Log.write("review: \(layout.marks.count) of \(s.list.fixes.count) fix(es) underlined in \(app)")
            if live { startLive() }
        } else {
            s.mode = .fallback
            session = s
            watch(s, observeField: false)
            Log.write("review: no text bounds" + (layout == nil ? "" : " on screen") + " in \(app), card below the field")
            showCard()
        }
    }

    // MARK: Card and island

    /// A click on an underline: make that fix current and open the popup (card or bubble) at the clicked word.
    func openCard(on index: Int, word: CGRect) {
        reopenCard = nil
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
        let fix = s.list.fixes[i]
        let dots: [ProgressDots.Dot] = s.list.fixes.indices.map { j in
            if j == i { return .current }
            switch s.list.fixes[j].status {
            case .pending: return .pending
            case .applied: return .applied
            case .skipped: return .skipped
            }
        }
        let fromReview = fix.source == .advanced || (fix.source == .checks && fix.isRemote)
        let isLocalOfflineCheck = fix.source == .checks && !fix.isRemote
        let localLabel = String(localized: "On this Mac")
        var footer: String
        let isCloudFix: Bool
        if isLocalOfflineCheck {
            footer = localLabel + " · " + String(localized: "Grammar checks")
            isCloudFix = false
        } else if fromReview {
            let provider = s.reviewProvider ?? s.remoteName ?? CloudProvider.deepSeek.name
            let model = s.reviewModel ?? settings.dualModel.name
            footer = "\(provider) · \(model)"
            isCloudFix = provider != localLabel
        } else {
            let place = s.remoteName ?? s.cloudProvider?.name ?? localLabel
            let head = s.modelName.hasPrefix(place + " ") || s.modelName.hasPrefix(place + " (")
                ? s.modelName
                : "\(place) · \(s.modelName)"
            footer = "\(head) · " + String(format: "%.1f s", s.checkDuration)
            isCloudFix = s.remoteName != nil || s.cloudProvider != nil
        }
        if let rate = s.aiRate { footer += " · " + String(localized: "AI rate \(rate.score)%") }
        let app = NSRunningApplication(processIdentifier: s.snapshot.pid)
        let muteAppName = app?.bundleIdentifier != nil ? (app?.localizedName ?? app?.bundleIdentifier) : nil
        let rawOriginal = fix.edit.original.trimmingCharacters(in: .whitespacesAndNewlines)
        let dictionaryWord: String? = (!rawOriginal.isEmpty
            && rawOriginal.count <= 40
            && !rawOriginal.contains(where: \.isWhitespace)
            && rawOriginal.rangeOfCharacter(from: .letters) != nil) ? rawOriginal : nil
        let state = CardState(category: fix.category, swap: swap, reason: fix.reason, dots: dots,
                              position: pos.n, pending: pos.total, footer: footer,
                              cloud: isCloudFix,
                              update: updateBadge(),
                              canMuteRule: !(fix.ruleID ?? "").isEmpty,
                              muteAppName: muteAppName,
                              dictionaryWord: dictionaryWord)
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


    func cardGone(_ why: String) {
        guard let w = moveOnWatch else { return }
        moveOnWatch = nil
        guard Date().timeIntervalSince(w.since) < 3 else { return }
        Log.write("apply: the card didn't stay on the next fix in \(w.app): \(why)")
    }


    func waitToReopenCard(in s: ReviewSession) {
        reopenID += 1
        let id = reopenID
        let app = NSRunningApplication(processIdentifier: s.snapshot.pid)?.bundleIdentifier ?? "pid \(s.snapshot.pid)"
        reopenCard = (id, Date(), app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let r = self.reopenCard, r.id == id else { return }
            self.reopenCard = nil
            if self.session != nil {
                Log.write("apply: the card didn't come back in \(r.app): the next fix wasn't underlined within 3 s")
            }
        }
    }

    /// Shows the island on the current fix (§5.6) and marks that fix in the underlines. `makeKey` gives it the
    /// review keys (at the start of a review, and after a click on an underline).
    func showIsland(makeKey: Bool = false) {
        guard let s = session else { return }
        guard let i = s.list.current, let pos = s.list.currentPosition, let swap = s.list.swap(at: i) else {
            reviewDone()
            return
        }
        let fix = s.list.fixes[i]
        let upcoming: [IslandFix] = s.list.pendingIndices.filter { $0 != i }.prefix(3).compactMap { j in
            s.list.swap(at: j).map { IslandFix(category: s.list.fixes[j].category, swap: $0) }
        }
        let reason = settings.explainFixes ? "\(fix.category.title) · \(fix.reason)" : fix.category.title
        if s.mode == .underlines { overlay.current = i }
        island.showReview(IslandReview(fix: IslandFix(category: fix.category, swap: swap), reason: reason,
                                       upcoming: upcoming, position: pos.n, pending: pos.total,
                                       update: updateBadge()),
                          field: s.snapshot.frame, makeKey: makeKey)
        startStrayKeysTimer()
    }

    // MARK: Navigation and closing

    /// ⇥ / Ignore: keep the text as it is. With underlines the card closes and the fix's underline goes; in
    /// the fallback the card moves on to the next fix.
    func ignoreCurrent() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current else { return }
        checks.ignore(s.list.fixes[i].edit, in: s.list.text)
        s.list.skip(at: i)
        session = s
        guard s.mode == .underlines else {
            showCard()
            return
        }
        if s.island {
            if s.list.isDone {
                reviewDone()
            } else {
                refreshUnderlines()
                showIsland()
            }
            return
        }
        popup.hide()
        overlay.current = nil
        if s.list.isDone { reviewDone() } else { refreshUnderlines() }
    }

    func muteCurrentRule() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current, let ruleID = s.list.fixes[i].ruleID, !ruleID.isEmpty else { return }
        checks.muteRule(ruleID)
        s.list.skip(at: i)
        session = s
        messages.toast(.info, String(localized: "Turned off this rule."),
                       detail: String(localized: "Restore it anytime in Settings › Writing"), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    func muteCurrentCategoryInApp() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current,
              let app = NSRunningApplication(processIdentifier: s.snapshot.pid),
              let bundleID = app.bundleIdentifier else { return }
        let category = s.list.fixes[i].category
        checks.muteCategory(category, in: bundleID)
        // Skip every pending fix of the same category in this open session immediately.
        for j in s.list.fixes.indices where s.list.fixes[j].status == .pending && s.list.fixes[j].category == category {
            s.list.skip(at: j)
        }
        session = s
        messages.toast(.info, String(localized: "Muted \(category.title) in \(app.localizedName ?? bundleID)."),
                       detail: String(localized: "Restore it anytime in Settings › Writing"), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    func addCurrentWordToDictionary() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current else { return }
        let word = s.list.fixes[i].edit.original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !word.contains(where: \.isWhitespace) else { return }
        var lines = settings.dictionaryText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !lines.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            lines.append(word)
            settings.dictionaryText = lines.joined(separator: "\n")
        }
        s.list.skip(at: i)
        session = s
        messages.toast(.success, String(localized: "Added “\(word)” to dictionary."), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    private func finishAfterSuppress(_ s: ReviewSession) {
        guard s.mode == .underlines else {
            showCard()
            return
        }
        if s.island {
            if s.list.isDone { reviewDone() } else { refreshUnderlines(); showIsland() }
            return
        }
        popup.hide()
        overlay.current = nil
        if s.list.isDone { reviewDone() } else { refreshUnderlines() }
    }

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
    /// `why` names a close the user didn't ask for (logged while an Apply's move-on is watched, `cardGone`).
    func closeCard(_ why: String? = nil) {
        if let why { cardGone(why) } else { moveOnWatch = nil; reopenCard = nil }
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

    /// No fix is pending. A hotkey review ends quietly; an automatic one stays up quietly (no underlines, no
    /// popup) and waits for the next check, until focus leaves the field.
    func reviewDone() {
        guard let s = session else { return }
        guard s.auto else {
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
    func endSession(placeCaret: Bool) {
        liveEarlyCloud?.task.cancel()
        liveEarlyCloud = nil
        checks.stopRuns()
        focusGraceWork?.cancel()
        focusGraceWork = nil
        settling = nil
        cardGone("the review ended")
        reopenCard = nil
        watcher?.stop()
        watcher = nil
        relayout?.cancel()
        relayout = nil
        valueCheck?.cancel()
        valueCheck = nil
        scrollCheck?.cancel()
        scrollCheck = nil
        overlay.hide()
        stopStrayKeysTimer()
        guard let s = session else { return }
        session = nil
        if let scheduler = s.scheduler { Task { await scheduler.cancel() } }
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
        if s.auto { DispatchQueue.main.async { [weak self] in self?.onAutomaticEnded?() } }
    }
}