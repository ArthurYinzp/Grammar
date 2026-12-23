import AppKit
import Carbon
import GrammarChecks
import GrammarCore

/// The automatic check: underlines while typing, without a hotkey. Subscribes to `ActiveSurfaceHub`, tracks the
/// focused field (`Target`), and drives the `CheckScheduler` that waits for a typing pause. It runs only while no
/// review is up; a review it opened goes on by itself (`ReviewController`, live).
@MainActor
final class AutomaticCheck {
    /// An app was just learned as a code editor: its mode changed.
    var onAppLearned: (() -> Void)?
    /// A hotkey check is running: it comes first.
    var hotkeyCheckRuns: () -> Bool = { false }

    private let settings: AppSettings
    private let models: ModelController
    private let checks: ChecksController
    private let messages: MessagePresenter
    private let review: ReviewPresenting
    private let surfaceHub: ActiveSurfaceHub

    /// The focused text area the automatic check watches, until focus moves.
    private struct Target {
        /// The focused element.
        let element: AXUIElement
        /// What the check reads: the element, or the document it is part of (`SurfaceResolver`).
        let surface: TextSurface
        let pid: pid_t
        /// Generation of the last snapshot processed for this target.
        var generation: UInt64 = 0
        /// The text last handed to the scheduler: a caret move that leaves it the same needs no new pass.
        var requested: String?
        /// The text seen at the last edit or focus, checked or not (an empty field too): a later different text
        /// means the user typed (`CheckPipeline.Scope.typing`).
        var seen: String?
        /// The field's text looked like code last time (`CodeDetector`): logged once, not checked.
        var code = false
        /// This field already counted for learned Manual (`CodeAppLearner`): one verdict per field.
        var judged = false
    }

    private var target: Target?
    /// Checks the focused field after a typing pause while no review is up, and the pipeline it runs on.
    private var scheduler: CheckScheduler?
    private var pipeline: CheckPipeline?
    /// Requests to `scheduler`, chained so they reach it in typing order.
    private var chain: Task<Void, Never>?
    /// When the text of the pending check was handed over (for the card's check time).
    /// The writing checks and DeepSeek's review of a text the base check found nothing in (`lookFurther`).
    private var furtherTask: Task<Void, Never>?
    /// Parallel Chinese translation review started as soon as the typing debounce fires, adopted on `done`.
    private let earlyCloud = EarlyTranslationTracker()
    /// Esc dismissed the underlines in this field: no automatic check there until focus moves.
    private var muted: TextSurface?
    /// Fields that counted for learned Manual this session, per app (compared with `CFEqual`, the last 50), so
    /// refocusing a field doesn't count again.
    private var learnSeen: [String: [AXUIElement]] = [:]
    /// The wait for focus to come back to the target (`focusChanged`).
    private var graceWork: FocusGraceToken?

    init(settings: AppSettings, models: ModelController, checks: ChecksController, messages: MessagePresenter,
         review: ReviewPresenting, surfaceHub: ActiveSurfaceHub) {
        self.settings = settings
        self.models = models
        self.checks = checks
        self.messages = messages
        self.review = review
        self.surfaceHub = surfaceHub
        surfaceHub.addSnapshotFocusHandler { [weak self] snapshot, el, pid in
            self?.focusChanged(el, pid: pid, snapshot: snapshot)
        }
        surfaceHub.addSnapshotEditHandler { [weak self] snapshot, caretOnly in
            self?.request(snapshot: snapshot, caretOnly: caretOnly)
        }
    }

    // MARK: On and off

    /// The tracker runs while "Underline mistakes as I type" is on. With Apple Intelligence available, checks
    /// stay on this Mac; with a saved DeepSeek key, DeepSeek alone or alongside Apple follows typing too.
    func update() {
        if settings.underlineAsYouType {
            surfaceHub.setAutomatic(true)
        } else {
            surfaceHub.setAutomatic(false)
            graceWork?.cancel()
            target = nil
            stop()
            if review.session?.auto == true { review.cancel() }
        }
    }

    /// The rules for which apps to follow changed, or Accessibility was just granted: look at the front app again. A
    /// pending check in an app that was just paused must not reach the model.
    func retarget() {
        stop()
        surfaceHub.retarget()
    }

    /// Drops the pending check (focus moved, the hotkey, the setting went off).
    func stop() {
        furtherTask?.cancel()
        furtherTask = nil
        earlyCloud.cancel()
        guard let scheduler else { return }
        let previous = chain
        previous?.cancel()
        chain = Task {
            await previous?.value
            await scheduler.cancel()
        }
    }

    /// The user dismissed the underlines of `surface`: no automatic check in it until focus moves, or the same
    /// underlines would come back at the next pause.
    func mute(_ surface: TextSurface) { muted = surface }

    /// A review or a hotkey check ended: if its field still has focus, the automatic check watches it again.
    /// True when a check of its text is on the way.
    @discardableResult
    func resume() -> Bool {
        guard let t = target, isIdle, surfaceHub.isFocused(t.element) else { return false }
        let snapshot = surfaceHub.capture(element: t.element, surface: t.surface, pid: t.pid)
        return request(snapshot: snapshot)
    }

    private var isIdle: Bool { review.session == nil && !hotkeyCheckRuns() }

    // MARK: The field

    /// Focus moved. A multi-line text area the user can type in becomes the target, and its text is checked
    /// after a pause (a field that already holds text gets underlined without typing).
    private func focusChanged(_ el: AXUIElement?, pid: pid_t, snapshot: ActiveSurfaceHub.Snapshot?,
                              settled: Bool = false) {
        graceWork?.cancel()
        // Another paragraph of the same document (`CompositeSurface`): still the same text. The target, its
        // bounds verdict and a review stay; the check only learns the new caret.
        if let el, let t = target, t.pid == pid, !CFEqual(el, t.element), t.surface.owns(el) {
            if review.session == nil {
                let snap = snapshot ?? surfaceHub.capture(element: el, surface: t.surface, pid: pid)
                request(snapshot: snap)
            }
            return
        }
        // Focus passes through something that isn't a text area between two blocks of a document (`focusGrace`):
        // keep the target and look again once it settles.
        if !settled, let t = target, t.pid == pid, t.surface.focusGrace > 0, !(el.map(AX.isEditableTextArea) ?? false) {
            graceWork = FocusGrace.wait(surface: t.surface, pid: pid, holding: { [weak self] in
                self?.review.holdsFocus ?? false
            }) { [weak self] back, now in
                guard let self, self.target?.pid == pid else { return }
                if back {
                    if self.review.session == nil {
                        let snap = self.surfaceHub.currentSnapshot.flatMap {
                            $0.pid == pid && t.surface.owns($0.element) ? $0 : nil
                        } ?? self.surfaceHub.capture(element: t.element, surface: t.surface, pid: pid)
                        self.request(snapshot: snap)
                    }
                } else {
                    let settledSnapshot = now.flatMap { self.surfaceHub.captureIfEditable(element: $0, pid: pid) }
                    self.focusChanged(now, pid: pid, snapshot: settledSnapshot, settled: true)
                }
            }
            return
        }
        stop()
        target = nil
        // Focus moved to another element: the mute ends. Nil focus (an Electron window while our panel is key, a
        // re-attach) keeps it, since focus usually comes back to the same field.
        if let m = muted, let el, !m.owns(el) { muted = nil }
        // Secure fields are never read; only editable text areas qualify (not URL bars, search boxes or
        // terminal output). The gates that can change while the field has focus are checked per request.
        guard let el, let snapshot, snapshot.pid == pid else { return }
        target = Target(element: el, surface: snapshot.surface, pid: pid)
        Log.write("auto: focus on a text area in \(Self.appID(pid))" + (muted != nil ? " (dismissed here)" : ""))
        request(snapshot: snapshot)
    }

    /// The gates of ⌃⌥G, checked before every automatic check, plus the automatic check's own: the field's app
    /// is in front, the app isn't a terminal or code editor, the user didn't dismiss the underlines here.
    private func allowed(_ t: Target) -> Bool {
        settings.underlineAsYouType && AccessibilityAccess.isTrusted(prompt: false) && isIdle
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid
            && settings.autoCheckAllowed(NSRunningApplication(processIdentifier: t.pid)?.bundleIdentifier)
            && muted.map({ !$0.owns(t.element) }) ?? true
            && !IsSecureEventInputEnabled()
    }

    private static func appID(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
    }

    // MARK: Requests

    /// The target's text changed (or it just got focus): hand it to the scheduler, which checks it after a
    /// typing pause. A review in progress handles its own edits (`ReviewController.syncLive`). `caretOnly`: only the
    /// caret moved (an editable web area), so nothing happens unless the text changed too.
    @discardableResult
    private func request(snapshot: ActiveSurfaceHub.Snapshot, caretOnly: Bool = false) -> Bool {
        guard var t = target, snapshot.pid == t.pid,
              snapshot.surface === t.surface || t.surface.owns(snapshot.element),
              snapshot.generation >= t.generation,
              allowed(t), let backend = models.backend() else { return false }
        t.generation = snapshot.generation
        let raw = snapshot.text
        let typing = t.seen.map { $0 != raw ?? "" } ?? false
        t.seen = raw ?? ""
        target = t
        if surfaceHub.shouldSuppressOwnWrite(pid: snapshot.pid, element: snapshot.element, text: raw) {
            return false
        }
        guard let text = raw, text.rangeOfCharacter(from: .letters) != nil else {
            stop()
            return false
        }
        if caretOnly, text == t.requested { return false }
        // What still runs is about the previous text.
        furtherTask?.cancel()
        furtherTask = nil
        earlyCloud.invalidateIfMismatch(with: text)
        let scan = CodeDetector.scan(text)
        if !t.judged, CodeAppLearner.isEvidence(scan.verdict, residualProse: scan.hasResidualProse) {
            t.judged = true
            target = t
            if learn(from: t, verdict: scan.verdict, residualProse: scan.hasResidualProse) { return false }
        }
        // A field that holds only code (a script, JSON, a terminal session) in an app that isn't on the skip
        // list: no automatic check while it looks like code. Select text and press ⌃⌥G to check it anyway.
        if CodeDetector.skipsAutomaticCheck(scan, protectTokens: settings.protectTokens) {
            if !t.code {
                Log.write("auto: the field in \(Self.appID(t.pid)) looks like code; no automatic check (select text and press \(settings.hotkey.display) to check it)")
            }
            target?.code = true
            stop()
            return false
        }
        let immediate = t.requested == nil
        t.code = false
        t.requested = text
        target = t
        let client = backend.corrector
        let pipe = checks.pipeline(for: backend)
        let scheduler = scheduler(for: pipe)
        let options = settings.checkOptions(for: NSRunningApplication(processIdentifier: t.pid)?.bundleIdentifier)
        // What's on screen around the caret; a scroll or the next edit brings the rest.
        // After typing (not on focus), a word the caret sits right after may be half typed: no fix for it yet.
        let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let scope = CheckPipeline.Scope(cursor: snapshot.selection?.location,
                                        visible: t.surface.visibleCharacterRange(),
                                        maxLength: power.autoMaxLength,
                                        typing: typing)
        // The card's time should be model time, not the debounce already spent before the request.
        let previous = chain
        chain = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await pipe.setClient(client, sameModel: true)
            await pipe.setOptions(options)
            guard !Task.isCancelled else { return }
            if immediate {
                await scheduler.checkNow(text, scope: scope)
            } else {
                await scheduler.textChanged(text, scope: scope)
            }
        }
        return true
    }

    /// The scheduler for the current pipeline (one per model, like the pipeline).
    private func scheduler(for pipe: CheckPipeline) -> CheckScheduler {
        if let s = scheduler, pipeline === pipe { return s }
        stop()
        pipeline = pipe
        let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let s = CheckScheduler(pipeline: pipe, delay: .milliseconds(power.debounceMilliseconds),
                               adaptiveDebounce: true,
                               onPassStart: { [weak self] text in
                                   Task { @MainActor in self?.startEarlyTranslationIfNeeded(for: text) }
                               }) { [weak self] update in
            Task { @MainActor in self?.arrived(update) }
        }
        scheduler = s
        return s
    }

    /// Launches remote Chinese-to-English translation immediately when the debounce fires (in parallel with
    /// the base pipeline) so mixed or pure-Chinese text doesn't wait serially behind English proofreading.
    private func startEarlyTranslationIfNeeded(for text: String) {
        guard let t = target, allowed(t), t.requested == text else { return }
        earlyCloud.startIfNeeded(for: text, within: t.surface.visibleCharacterRange(), checks: checks)
    }

    private func takeEarlyCloud(for text: String, within: NSRange?) -> Task<AdvancedChecker.Result, Error>? {
        earlyCloud.take(for: text, within: within)
    }

    /// Learned Manual: counts this field's verdict for its app (once per field). When the app has just been
    /// learned as a code editor, it goes Manual: the automatic check stops following it, and a message says so
    /// once, with a way to change it. Returns true then.
    private func learn(from t: Target, verdict: CodeDetector.Verdict, residualProse: Bool) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: t.pid), let id = app.bundleIdentifier else { return false }
        let seen = learnSeen[id, default: []]
        guard !seen.contains(where: { CFEqual($0, t.element) }) else { return false }
        learnSeen[id] = Array((seen + [t.element]).suffix(50))
        guard settings.noteField(bundleID: id, verdict: verdict, residualProse: residualProse) else { return false }
        let name = app.localizedName ?? id
        Log.write("auto: \(id) looks like a code editor (\(CodeAppLearner.threshold) code fields, no prose); "
            + "Manual by default now")
        settings.noteChecked(bundleID: id, name: name)
        stop()
        // Not inline: this runs inside the focus tracker's AXObserver callback, and retargeting tears that
        // observer down.
        DispatchQueue.main.async { [weak self] in self?.onAppLearned?() }
        return true
    }

    // MARK: Results

    private func pass(_ t: Target, _ text: String) -> ChecksController.Pass {
        .init(text: text, within: t.surface.visibleCharacterRange(), field: text, scopeLocation: 0, surface: t.surface)
    }

    /// An automatic check reported a paragraph. The first usable fixes go on screen immediately; later paragraphs
    /// merge into that review without replacing underlines that are still valid. When the pass finishes, the
    /// session becomes live and DeepSeek reviews the same text if a key is saved.
    private func arrived(_ update: CheckScheduler.Update) {
        guard let t = target, let pipe = pipeline, checks.isCurrent(pipe) else { return }
        if let error = update.error {
            if update.done {
                Log.write("auto check failed: \(error)")
                earlyCloud.cancel()
                // If an earlier partial paragraph already opened an auto review in non-live mode, promote it
                // to live so typing still updates it instead of leaving it permanently stuck non-live.
                if let open = review.session, open.auto, !open.live {
                    review.startLive()
                }
            }
            return
        }
        guard let result = update.result else { return }
        let pass = pass(t, update.text)

        // A partial pass opened the review already. Merge paragraph by paragraph until the pass is done; the
        // original scheduler keeps finishing, so the review stays non-live during that first pass.
        if let open = review.session, open.auto {
            guard update.text == open.list.text, t.pid == open.snapshot.pid, t.surface.owns(open.snapshot.element),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid else { return }
            review.mergePass(edits: checks.usable(result.edits, in: pass), covered: result.covered)
            guard update.done else { return }
            if review.session?.live == false { review.startLive() }
            if let s = review.session {
                checks.follow(pass, target: .forReview(review, session: s.id),
                              cloud: takeEarlyCloud(for: update.text, within: pass.within))
            }
            return
        }

        guard allowed(t) else { return }
        let edits = checks.usable(result.edits, in: pass)
        if result.requests > 0 || !edits.isEmpty {
            Log.write("auto check: \(edits.count) fix(es), \(result.requests) request(s)"
                + (result.foreignChunks > 0 ? ", \(result.foreignChunks) non-English paragraph(s)" : ""))
        }
        if edits.isEmpty {
            if update.done { lookFurther(pass, pipe: pipe, cloud: takeEarlyCloud(for: update.text, within: pass.within)) }
        } else if let id = open(t, text: update.text, list: FixList(text: update.text, edits: edits), pipe: pipe,
                                live: update.done), update.done {
            checks.follow(pass, target: .forReview(review, session: id),
                          cloud: takeEarlyCloud(for: update.text, within: pass.within))
        }
    }

    /// Opens the automatic check's review on `list`, after reading the field again with the hotkey's checks (secure
    /// input, secure field, focus): it must still be this field, holding exactly `text`. Nil when it isn't.
    private func open(_ t: Target, text: String, list: FixList, pipe: CheckPipeline, live: Bool,
                      rate: AIRateNote? = nil, reviewProvider: String? = nil, reviewModel: String? = nil) -> Int? {
        guard let snap = try? FieldReader.snapshotNow(pid: t.pid), t.surface.owns(snap.element), snap.text == text else { return nil }
        if let app = NSRunningApplication(processIdentifier: t.pid), let id = app.bundleIdentifier {
            settings.noteChecked(bundleID: id, name: app.localizedName ?? id)
        }
        var s = ReviewSession(snapshot: snap, scopeLocation: 0, island: settings.popupStyle == .island,
                              fieldText: snap.text, basis: snap.text, list: list,
                              modelName: models.activeName, cloudProvider: models.usingCloud ? settings.cloudModel.provider : nil,
                              liveEligible: true, pipeline: pipe, auto: true)
        s.aiRate = rate
        s.reviewProvider = reviewProvider
        s.reviewModel = reviewModel
        return review.open(s, live: live)
    }

    /// The base pipeline found nothing: run every enabled rule and span check, and DeepSeek's review (adopting
    /// an already-running `cloud` translation task when present). Any finding opens the automatic review.
    private func lookFurther(_ pass: ChecksController.Pass, pipe: CheckPipeline,
                             cloud: Task<AdvancedChecker.Result, Error>? = nil) {
        let enabled = checks.enabledChecks(onDemand: false)
        let offline = ChecksController.local(enabled)
        let reviewer = cloud == nil ? checks.dualReviewer(for: pass.text) : nil
        guard !enabled.isEmpty || cloud != nil || reviewer != nil else { return }
        furtherTask?.cancel()
        furtherTask = Task { @MainActor in
            /// The target, while this text is still worth showing anything on.
            @MainActor func current() -> Target? {
                guard !Task.isCancelled, let t = self.target, t.surface === pass.surface, self.allowed(t) else { return nil }
                return t
            }
            let context = self.checks.advancedContext(for: pass.text)
            func start(_ some: [any Check]) -> Task<ChecksController.Found?, Error> {
                Task { @MainActor in try await self.checks.run(some, on: pass, protectBlocks: true) }
            }
            // The offline rules by themselves, and next to them everything that asks DeepSeek.
            let offlineTask = offline.isEmpty ? nil : start(offline)
            let allTask = offline.count == enabled.count ? nil : start(enabled)
            let cloudTask: Task<AdvancedChecker.Result, Error>? = cloud ?? reviewer.map { r in
                Task { try await r.check(pass.text, within: pass.within, context: context) }
            }
            var handedOver = false
            defer {
                offlineTask?.cancel()
                if !handedOver {
                    allTask?.cancel()
                    cloudTask?.cancel()
                }
            }

            var list = FixList(text: pass.text, edits: [])
            if let offlineTask, let (fixes, result) = try? await withTaskCancellationHandler(
                operation: { try await offlineTask.value }, onCancel: { offlineTask.cancel() }) {
                list.mergeReview(fixes, source: .checks, checked: pass.text, covered: result.covered)
            }
            guard let now = current() else { return }
            if !list.isEmpty {
                // Found on this Mac: shown at once, and DeepSeek's join them.
                guard let id = self.open(now, text: pass.text, list: list, pipe: pipe, live: true) else { return }
                handedOver = true
                if cloudTask != nil || allTask != nil {
                    self.checks.follow(pass, target: .forReview(self.review, session: id), cloud: cloudTask, found: allTask,
                                       localShown: true)
                }
                return
            }
            var rate: AIRateNote?
            if let cloudTask {
                do {
                    let r = try await withTaskCancellationHandler { try await cloudTask.value } onCancel: { cloudTask.cancel() }
                    guard current() != nil else { return }
                    let found = self.checks.reviewed(r, of: pass)
                    list.mergeAdvanced(found.fixes, checked: pass.text, covered: r.covered)
                    rate = found.rate
                } catch {
                    guard current() != nil, !ChecksController.isCancellation(error) else { return }
                    self.checks.cloudReviewFailed(error, asked: false)
                }
            }
            if let allTask, let (fixes, result) = try? await withTaskCancellationHandler(
                operation: { try await allTask.value }, onCancel: { allTask.cancel() }) {
                list.mergeReview(fixes, source: .checks, checked: pass.text, covered: result.covered)
            }
            guard (!list.isEmpty || rate?.hasHighlights == true), let t = current() else { return }
            _ = self.open(t, text: pass.text, list: list, pipe: pipe, live: true,
                          rate: rate, reviewProvider: cloudTask == nil ? nil : self.models.remoteProviderName,
                          reviewModel: cloudTask == nil ? nil : self.models.remoteModelName)
        }
    }
}