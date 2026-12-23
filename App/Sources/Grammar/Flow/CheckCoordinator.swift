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
    /// The result was stale because the user typed on: the automatic check takes over.
    var onFieldChanged: (() -> Void)?

    private let settings: AppSettings
    private let models: ModelController
    private let checks: ChecksController
    private let messages: MessagePresenter
    private let review: ReviewPresenting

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
        let started = Date()
        /// False for a selection, which is checked as it is: no code blocks are looked for in it.
        let wholeField: Bool
    }

    func check() {
        messages.clear()
        cancel()  // stops a running check; ⌃⌥G again also clears the underlines of the last one
        willStart?()
        guard let front = allowedApp(), let job = makeJob(in: front) else { return }

        generation += 1
        let id = generation
        spaceChangedDuringCheck = false
        onChecking?(true, String(localized: "Checking…"))
        messages.showChecking(model: job.modelName, local: job.backend.isLocal, field: job.snap.frame)
        checks.reviewStarts()
        task = Task { @MainActor in
            // Apple's model or DeepSeek handles local spelling/basic grammar; DeepSeek reviews the same text next to
            // it for complex grammar, long sentences and the higher-level checks.
            let remoteProvider = self.models.remoteProviderName
            let remoteModel = self.models.remoteModelName
            let cloud = self.checks.dualReviewer(for: job.pass.text).map { r in
                let context = self.checks.advancedContext(for: job.pass.text)
                return Task {
                    try await r.check(job.pass.text, protectBlocks: job.wholeField, context: context)
                }
            }
            let handedOver = await self.run(job, id: id, cloud: cloud,
                                            remoteProvider: remoteProvider, remoteModel: remoteModel)
            if !handedOver { cloud?.cancel() }
            if self.generation == id {
                self.task = nil
                self.onChecking?(false, nil)
            }
        }
    }

    /// The frontmost app when ⌃⌥G may read it; otherwise says why not.
    private func allowedApp() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        // Off in this app (Settings › Apps, §5.8, or popover › Pause in {App}): nothing is read.
        if let front, settings.appMode(front.bundleIdentifier) == .off {
            let name = front.localizedName ?? String(localized: "this app")
            if settings.isOffByDefault(front.bundleIdentifier), let category = AppRules.category(of: front.bundleIdentifier) {
                // A password manager or remote desktop on the built-in list.
                messages.toast(.info, String(localized: "Grammar is off in \(name)."),
                               detail: String(localized: "\(category.pluralTitle) are skipped · turn it on in Settings › Apps"), near: nil)
            } else {
                messages.toast(.info, String(localized: "Grammar is paused in \(name)."),
                               detail: String(localized: "Turn it back on in the menu-bar popover or Settings › Apps"), near: nil)
            }
            return nil
        }
        guard AX.isTrusted(prompt: false) else {
            messages.showAccessibilityMissing()
            return nil
        }
        return front
    }

    /// Reads the focused field (the selection if there is one). Nil, with a message, when nothing can be checked.
    private func makeJob(in front: NSRunningApplication) -> Job? {
        models.refreshApple()
        guard let backend = models.backend() else {
            messages.showModelNotReady(models.apple)
            return nil
        }
        AX.prepare(app: front)
        if let id = front.bundleIdentifier { settings.noteChecked(bundleID: id, name: front.localizedName ?? id) }
        let snap: FieldSnapshot
        do {
            snap = try AX.snapshot(pid: front.processIdentifier)
        } catch {
            messages.showSnapshotError(error, appName: front.localizedName)
            return nil
        }
        let ns = snap.text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let scope = snap.selection.flatMap { $0.length > 0 && NSMaxRange($0) <= ns.length ? $0 : nil } ?? whole
        let text = ns.substring(with: scope)
        guard text.rangeOfCharacter(from: .letters) != nil else {
            Log.write("check: nothing to check in \(front.bundleIdentifier ?? "pid \(front.processIdentifier)"); "
                + AX.emptyFieldDescription(snap, scope: scope))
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

    /// Runs the check and shows its result once all sources (pipeline, enabledChecks, cloud) have returned and merged.
    private func run(_ job: Job, id: Int, cloud: Task<AdvancedChecker.Result, Error>?,
                     remoteProvider: String, remoteModel: String) async -> Bool {
        let pass = job.pass, snap = job.snap
        // Start enabled local rules, skills and composed span checks in parallel with the base pipeline and cloud review.
        let enabledWritingChecks = checks.enabledChecks(onDemand: true)
        let writingChecksTask: Task<(fixes: [ReviewFix], result: CheckRunner.Result)?, Never>? = enabledWritingChecks.isEmpty
            ? nil
            : Task { @MainActor in
                try? await self.checks.run(enabledWritingChecks, on: pass, protectBlocks: job.wholeField)
            }
        defer { writingChecksTask?.cancel() }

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
                           detail: String(localized: "Details: menu › Show Grammar Log"), near: snap.frame)
            return false
        }
        guard isCurrent(id), fieldStillThere(snap) else { return false }
        var list = FixList(text: pass.text, edits: checks.usable(result.edits, in: pass))
        // Await the parallel writing checks and merge their findings.
        if let writingChecksTask,
           let (fixes, rules) = await withTaskCancellationHandler(
               operation: { await writingChecksTask.value },
               onCancel: { writingChecksTask.cancel() }
           ) {
            list.mergeReview(fixes, source: .checks, checked: pass.text, covered: rules.covered)
        }
        guard isCurrent(id) else { return false }
        // Always wait for the cloud review before consolidating and opening the review so all suggestions arrive together.
        var reviewed: AdvancedChecker.Result?
        var rate: AIRateNote?
        var cloudFailed = false
        if let cloud {
            onChecking?(true, String(localized: "Reviewing with \(remoteModel)…"))
            do {
                let r = try await withTaskCancellationHandler { try await cloud.value } onCancel: { cloud.cancel() }
                let fixes = checks.usable(r.fixes, in: pass)
                list.mergeAdvanced(fixes, checked: pass.text, covered: r.covered)
                rate = ChecksController.aiRateNote(r.aiRate, in: pass.text, domain: checks.domain(for: pass.text))
                ChecksController.log(r, fixes: fixes.count, rate: rate)
                reviewed = r
            } catch {
                if isCurrent(id), !Task.isCancelled, !ChecksController.isCancellation(error) {
                    cloudFailed = true
                    checks.cloudReviewFailed(error)
                }
            }
        }
        // The checks above took time too: the text and the app may have changed since the pipeline answered.
        guard isCurrent(id), fieldStillThere(snap) else { return false }
        list.consolidateBySentence()
        if result.foreignChunks > 0 {
            Log.write("check: \(result.foreignChunks) non-English paragraph(s), not sent")
        }
        guard !list.isEmpty || (rate?.hasHighlights == true) else {
            if isCurrent(id), !cloudFailed { messages.clear() }
            return false
        }
        var session = ReviewSession(snapshot: snap, scopeLocation: pass.scopeLocation,
                                    island: settings.popupStyle == .island,
                                    fieldText: snap.text, basis: snap.text, list: list, modelName: job.modelName,
                                    cloudProvider: job.backend.cloudProvider,
                                    checkDuration: Date().timeIntervalSince(job.started),
                                    liveEligible: settings.underlineAsYouType && job.wholeField,
                                    pipeline: job.pipeline)
        if reviewed != nil {
            session.aiRate = rate
            session.reviewProvider = remoteProvider
            session.reviewModel = remoteModel
        }
        guard review.open(session, live: true) != nil else {
            if isCurrent(id), !cloudFailed { messages.clear() }
            return false
        }
        return true
    }

    private func isCurrent(_ id: Int) -> Bool { generation == id && task != nil }

    /// The checked field is still in front and still holds the checked text. Never lay old ranges over new text, or
    /// underlines over another app (§12 edge cases).
    private func fieldStillThere(_ snap: FieldSnapshot) -> Bool {
        if spaceChangedDuringCheck || NSWorkspace.shared.frontmostApplication?.processIdentifier != snap.pid {
            Log.write("check: the field isn't in front any more; result dropped")
            messages.toast(.info, String(localized: "The field you checked isn't in front any more."),
                           detail: String(localized: "Check it again with \(settings.hotkey.display)"), near: nil)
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
            DispatchQueue.main.async { self.onFieldChanged?() }
            return false
        }
        return true
    }

}