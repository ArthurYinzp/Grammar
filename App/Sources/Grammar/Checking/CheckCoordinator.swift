import AppKit
import GrammarChecks
import GrammarCore

/// The hotkey check, ⌃⌥G: the app's gates → a snapshot of the focused field → the pipeline, the writing checks and
/// DeepSeek's review → a review (`ReviewPresenting`), or a message why there is none. One check at a time.
@MainActor
final class CheckCoordinator {
    /// A check is about to start: close the popover, stop the automatic check.
    var willStart: (() -> Void)?
    /// A check runs (with a progress line) or has ended.
    var onChecking: ((Bool, String?) -> Void)?
    /// The result was stale because the user typed on. True when the automatic check takes over.
    var onFieldChanged: (() -> Bool)?
    /// How long a check without local fixes waits for DeepSeek.
    static let reviewLimit = Duration.seconds(45)

    private let settings: AppSettings
    private let models: ModelController
    private let checks: ChecksController
    private let messages: MessagePresenter
    private let review: ReviewPresenting
    private let gate: FieldGate

    private var task: Task<Void, Never>?
    /// Goes up per check and on cancel: an older check drops its results.
    private var generation = 0
    /// The user switched Spaces while the running check was waiting for the model.
    private var spaceChangedDuringCheck = false

    init(settings: AppSettings, models: ModelController, checks: ChecksController, messages: MessagePresenter,
         review: ReviewPresenting) {
        self.settings = settings
        self.models = models
        self.checks = checks
        self.messages = messages
        self.review = review
        gate = FieldGate(settings: settings, messages: messages)
    }

    var isRunning: Bool { task != nil }

    /// Stops a running check and ends the review without a toast. Applied fixes stay in the field.
    func cancel() {
        task?.cancel()
        task = nil
        generation += 1
        onChecking?(false, nil)
        review.cancel()
    }

    /// Another Space came forward: a running check keeps going, but its result is dropped.
    func spaceChanged() {
        if isRunning { spaceChangedDuringCheck = true }
    }

    // MARK: The check

    /// What one check works on.
    private struct Job {
        let snap: FieldSnapshot
        let scope: NSRange
        let pass: ChecksController.Pass
        let backend: CheckBackend
        let pipeline: CheckPipeline
        let options: CheckOptions
        let modelName: String
        /// False for a selection, which is checked as it is: no code blocks are looked for in it.
        let wholeField: Bool
    }

    func check() {
        messages.clear()
        cancel()  // stops a running check; ⌃⌥G again also clears the underlines of the last one
        willStart?()
        guard let front = gate.frontApp(whenOff: .explained) else { return }

        generation += 1
        let id = generation
        spaceChangedDuringCheck = false
        task = Task { @MainActor in
            await self.check(front, id: id)
            if self.generation == id {
                self.task = nil
                self.onChecking?(false, nil)
            }
        }
    }

    private func check(_ front: NSRunningApplication, id: Int) async {
        guard let job = await makeJob(in: front), isCurrent(id) else { return }
        onChecking?(true, String(localized: "Checking…"))
        messages.showChecking(model: job.modelName, local: job.backend.isLocal, field: job.snap.frame)
        // Apple's model or DeepSeek handles local spelling/basic grammar; DeepSeek reviews the same text next to
        // it for complex grammar, long sentences and the higher-level checks.
        let cloud = checks.dualReviewer(for: job.pass.text).map { r in
            let context = checks.advancedContext(for: job.pass.text)
            return Task {
                try await r.check(job.pass.text, protectBlocks: job.wholeField, context: context)
            }
        }
        let handedOver = await run(job, id: id, cloud: cloud)
        if !handedOver { cloud?.cancel() }
    }

    /// Reads the focused field (the selection if there is one). Nil, with a message, when nothing can be checked.
    private func makeJob(in front: NSRunningApplication) async -> Job? {
        models.refreshApple()
        guard let backend = models.backend() else {
            messages.showModelNotReady(models.apple)
            return nil
        }
        AX.prepare(app: front)
        if let id = front.bundleIdentifier { settings.noteChecked(bundleID: id, name: front.localizedName ?? id) }
        guard let snap = await gate.read(front) else { return nil }
        let ns = snap.text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let scope = snap.selection.flatMap { $0.length > 0 && NSMaxRange($0) <= ns.length ? $0 : nil } ?? whole
        let text = ns.substring(with: scope)
        guard text.rangeOfCharacter(from: .letters) != nil else {
            Log.write("check: nothing to check in \(front.bundleIdentifier ?? "pid \(front.processIdentifier)"); "
                + FieldReader.emptyFieldDescription(snap, scope: scope))
            messages.toast(.info, String(localized: "Nothing to check"), near: snap.frame)
            return nil
        }
        // Settings › Writing and Settings › Apps (stage 9). Only the prompt choice reaches the model (English
        // variant): the same string for every request until the user changes it. The rest filters the edits.
        let options = settings.checkOptions(for: front.bundleIdentifier)
        Log.write("check: \(options.variant.rawValue), \(options.level.rawValue)"
            + (options.casual ? ", casual" : "") + (options.protectTokens ? ", protect" : "")
            + (backend.cloudProvider.map { ", cloud \($0.name) \(models.remoteModelName)" } ?? "")
            + (models.usingApple ? ", \(AppleModel.displayName)" : ""))
        // The pipeline's cache makes a second check, and the re-checks of a live review, send only the sentences
        // that changed.
        return Job(snap: snap, scope: scope,
                   pass: .init(text: text, within: nil, field: snap.text, scopeLocation: scope.location, surface: snap.surface),
                   backend: backend, pipeline: checks.pipeline(for: backend), options: options,
                   modelName: models.activeName, wholeField: NSEqualRanges(scope, whole))
    }

    /// Runs the check. Fixes found on this Mac are shown as soon as they're there, and DeepSeek's join them when they
    /// arrive. Without any, the check waits for DeepSeek before it says so. True when `cloud` went to the open review.
    private func run(_ job: Job, id: Int, cloud: Task<AdvancedChecker.Result, Error>?) async -> Bool {
        let pass = job.pass, snap = job.snap
        // The writing checks run next to the base pipeline: the offline ones by themselves, and all of them together when
        // some ask DeepSeek.
        let enabled = checks.enabledChecks(onDemand: true)
        let offline = ChecksController.local(enabled)
        func start(_ some: [any Check]) -> Task<ChecksController.Found?, Error> {
            Task { @MainActor in try await self.checks.run(some, on: pass, protectBlocks: job.wholeField) }
        }
        let offlineTask = offline.isEmpty ? nil : start(offline)
        let allTask = offline.count == enabled.count ? nil : start(enabled)
        var handedOver = false
        defer {
            offlineTask?.cancel()
            if !handedOver { allTask?.cancel() }
        }

        let result: CheckPipeline.Result
        do {
            await job.pipeline.setClient(job.backend.corrector, sameModel: true)
            await job.pipeline.setOptions(job.options)
            result = try await job.pipeline.check(pass.text, scope: .init(maxLength: .max, protectBlocks: job.wholeField)) { partial in
                let done = partial.covered.count, total = partial.totalChunks
                guard total > 1, done < total else { return }
                Task { @MainActor in
                    guard self.isCurrent(id) else { return }
                    self.onChecking?(true, String(localized: "Checking paragraph \(done + 1) of \(total)…"))
                }
            }
        } catch {
            guard isCurrent(id), !Task.isCancelled, !ChecksController.isCancellation(error) else { return false }
            messages.toast(.error, String(localized: "Check failed: \(error.localizedDescription)"),
                           actionTitle: String(localized: "Try again"), action: { [weak self] in self?.check() },
                           near: snap.frame)
            return false
        }
        guard isCurrent(id), fieldStillThere(snap) else { return false }
        var list = FixList(text: pass.text, edits: checks.usable(result.edits, in: pass))
        if let offlineTask, let (fixes, rules) = try? await withTaskCancellationHandler(
            operation: { try await offlineTask.value }, onCancel: { offlineTask.cancel() }) {
            list.mergeReview(fixes, source: .checks, checked: pass.text, covered: rules.covered)
        }
        guard isCurrent(id) else { return false }
        if result.foreignChunks > 0 {
            Log.write("check: \(result.foreignChunks) non-English paragraph(s), not sent")
        }

        if !list.isEmpty {
            guard fieldStillThere(snap) else { return false }
            list.consolidateDependent()
            guard let open = review.open(session(job, list: list), live: true) else {
                if isCurrent(id) { messages.clear() }
                return false
            }
            handedOver = true
            // Without DeepSeek there's nothing to come, unless a check needs it (`follow`).
            if cloud != nil || allTask != nil {
                checks.follow(pass, target: .forReview(review, session: open), cloud: cloud, found: allTask,
                              localShown: true, asked: true,
                              onUnfinished: { [weak self] in self?.sayUnfinished(near: snap.frame) })
            }
            return true
        }

        var rate: AIRateNote?
        // DeepSeek's review said nothing, or not about all of the text; `refused`: the user was told why.
        var unfinished = false, refused = false
        let deadline = ContinuousClock.now + Self.reviewLimit
        if cloud != nil || allTask != nil {
            onChecking?(true, String(localized: "Reviewing with \(models.remoteModelName)…"))
        }
        if let cloud {
            switch await ChecksController.answer(of: cloud, by: deadline) {
            case .answered(let r):
                let found = checks.reviewed(r, of: pass)
                list.mergeAdvanced(found.fixes, checked: pass.text, covered: r.covered)
                rate = found.rate
                unfinished = r.failed > 0
            case .late:
                Log.write("cloud review: no answer in \(Self.reviewLimit)")
                unfinished = true
            case .failed(let error):
                guard isCurrent(id), !ChecksController.isCancellation(error) else { return false }
                refused = true
                checks.cloudReviewFailed(error, near: snap.frame, asked: true)
            }
        }
        if let allTask, isCurrent(id), !refused {
            switch await ChecksController.answer(of: allTask, by: deadline) {
            case .answered(let found?):
                list.mergeReview(found.fixes, source: .checks, checked: pass.text, covered: found.result.covered)
                if ChecksController.isUnfinished(found.result) { unfinished = true }
            case .answered(nil):
                break
            case .late, .failed:
                unfinished = true
            }
        }
        // The checks above took time too: the text and the app may have changed since the pipeline answered.
        guard isCurrent(id), fieldStillThere(snap) else { return false }
        list.consolidateDependent()
        if !list.isEmpty || rate?.hasHighlights == true {
            var s = session(job, list: list)
            s.aiRate = rate
            if cloud != nil {
                s.reviewProvider = models.remoteProviderName
                s.reviewModel = models.remoteModelName
            }
            if review.open(s, live: true) == nil, isCurrent(id), !refused, !unfinished { messages.clear() }
        } else if !refused, !unfinished {
            let m = CheckMessage.withoutFixes(result)
            messages.toast(m.kind, m.title, symbol: m.kind == .warning ? "exclamationmark.triangle" : nil, near: snap.frame)
        }
        if unfinished, !refused { sayUnfinished(near: snap.frame) }
        return false
    }

    private func session(_ job: Job, list: FixList) -> ReviewSession {
        ReviewSession(snapshot: job.snap, scopeLocation: job.pass.scopeLocation, island: settings.popupStyle == .island,
                      fieldText: job.snap.text, basis: job.snap.text, list: list, modelName: job.modelName,
                      cloudProvider: job.backend.cloudProvider,
                      liveEligible: settings.underlineAsYouType && job.wholeField, pipeline: job.pipeline)
    }

    /// DeepSeek timed out, was offline or answered only part of the text. A new check sends only what is missing.
    private func sayUnfinished(near frame: CGRect?) {
        messages.toast(.warning, String(localized: "DeepSeek review didn't finish"),
                       detail: models.usingApple ? String(localized: "Basic check done on this Mac") : nil,
                       symbol: "exclamationmark.triangle",
                       actionTitle: String(localized: "Try again"), action: { [weak self] in self?.check() },
                       near: frame, duration: 6)
    }

    private func isCurrent(_ id: Int) -> Bool { generation == id && task != nil }

    /// The checked field is still in front and still holds the checked text. Never lay old ranges over new text, or
    /// underlines over another app (§12 edge cases).
    private func fieldStillThere(_ snap: FieldSnapshot) -> Bool {
        if spaceChangedDuringCheck || NSWorkspace.shared.frontmostApplication?.processIdentifier != snap.pid {
            Log.write("check: the field isn't in front any more; result dropped")
            messages.toast(.info, String(localized: "Check stopped: another window is in front"), near: nil)
            return false
        }
        if AX.secureInputIsOn {
            Log.write("check: secure input turned on while checking; result dropped")
            messages.clear()
            return false
        }
        guard snap.surface.text() == snap.text else {
            Log.write("check: the field changed while checking; stale result dropped")
            messages.clear()  // island style: nothing is being checked any more
            // Not inline: the automatic check starts only once this one is over.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isRunning, self.review.session == nil, self.onFieldChanged?() != true else { return }
                self.messages.toast(.info, String(localized: "The text changed during the check"),
                                    actionTitle: String(localized: "Check again"), action: { [weak self] in self?.check() },
                                    near: snap.frame)
            }
            return false
        }
        return true
    }
}
