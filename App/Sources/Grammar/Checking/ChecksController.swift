import AppKit
import GrammarChecks
import GrammarCore

/// What a check is made of, shared by the hotkey check, the automatic check and the live review: the sentence
/// pipeline, dual mode's DeepSeek reviewer and the writing checks of `GrammarChecks` (which run is `CheckRegistry`'s
/// rule), and the user's filters on what they find. Runs the parts that answer after the review opened (`follow`) and
/// merges them into it. Their caches live as long as this object, so typing sends only changed paragraphs.
@MainActor
final class ChecksController {
    /// A text that was checked, and the field it came from.
    struct Pass {
        /// The checked text; findings' ranges refer to it.
        var text: String
        /// Only the paragraphs in this range (what's on screen); nil: all of it.
        var within: NSRange?
        /// The whole field value, in which `text` starts at `scopeLocation`.
        var field: String
        var scopeLocation: Int
        var surface: TextSurface
    }

    /// Narrow callback bundle handed to `follow(_:target:...)` so `ChecksController` never holds a back-reference
    /// to `ReviewPresenting` (breaking the `ReviewController ↔ ChecksController` cycle).
    @MainActor
    struct ReviewFollowTarget {
        let sessionID: Int
        let isActive: @MainActor () -> Bool
        let errorAnchor: @MainActor () -> CGRect?
        let merge: @MainActor (_ why: String, _ change: (inout ReviewSession) -> Void) -> Void
        /// Everything has arrived (or failed).
        let ended: @MainActor () -> Void

        static func forReview(_ review: ReviewPresenting, session id: Int) -> ReviewFollowTarget {
            ReviewFollowTarget(
                sessionID: id,
                isActive: { [weak review] in review?.session?.id == id },
                errorAnchor: { [weak review] in review?.session?.snapshot.frame },
                merge: { [weak review] why, change in review?.merge(into: id, why: why, change) },
                ended: { [weak review] in review?.followEnded(id) }
            )
        }
    }

    private let settings: AppSettings
    private let models: ModelController
    private let messages: MessagePresenter
    /// Editable rule sets from Settings › Skills. Nil in isolated tests that do not install a skill folder.
    private let skills: SkillsStore?
    /// The bundle ID of the app checks run in.
    private let targetBundle: () -> String?

    private var pipeline = KeyedCache<CheckPipeline>()
    /// Dual mode's cloud review (DeepSeek, `AdvancedChecker`) and the model and key it was made for.
    private var reviewer = KeyedCache<AdvancedChecker>()
    /// The composed DeepSeek review of the span checks and what it was composed of (`composedReview`).
    private var composer = KeyedCache<ReviewComposer>()
    private let runner = CheckRunner()
    /// The cloud review and the writing checks running now (one of each: a newer pass cancels the older).
    private var reviewTask: Task<Void, Never>?
    private var checksTask: Task<Void, Never>?
    /// How many of the two are still to answer, for the `follow` with this number.
    private var follow = (id: 0, running: 0)
    private var failureNotice = CloudFailureNotice()

    init(settings: AppSettings, models: ModelController, messages: MessagePresenter,
         targetBundle: @escaping () -> String?, skills: SkillsStore? = nil) {
        self.settings = settings
        self.models = models
        self.messages = messages
        self.targetBundle = targetBundle
        self.skills = skills
    }

    // MARK: What runs

    /// Some model can check now.
    var canCheck: Bool { models.isUsable }

    /// The shared pipeline for the backend's model; a different model starts with an empty cache.
    func pipeline(for b: CheckBackend) -> CheckPipeline {
        pipeline.value(for: b.key) {
            let p = CheckPipeline(client: b.corrector)
            let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
            let lanes = min(b.lanes ?? 1, power.pipelineLanes)
            if lanes > 1 { Task { await p.setMaxConcurrentRequests(lanes) } }
            return p
        }
    }

    /// `p` is still the pipeline of the model in use.
    func isCurrent(_ p: CheckPipeline) -> Bool { p === pipeline.value }

    /// Unified resolved policy for the active app and current text.
    private func policy(for text: String = "") -> WritingPolicy {
        settings.policy(
            for: targetBundle(),
            text: text,
            hasDeepSeek: models.hasDeepSeek
        )
    }

    /// Resolved writing domain for the active app and `text`.
    func domain(for text: String = "") -> WritingDomain {
        policy(for: text).domain
    }

    /// Writing context enriched with the resolved writing domain for `text`.
    func checkContext(for text: String = "") -> CheckContext {
        var ctx = settings.checkContext
        ctx.domain = policy(for: text).domain
        return ctx
    }

    /// Advanced-reviewer prompt context enriched with the resolved writing domain for `text`.
    func advancedContext(for text: String = "") -> AdvancedPromptContext {
        checkContext(for: text).advancedContext
    }

    /// Dual-mode reviewer: cloud DeepSeek runs when `onlineChecksEnabled` is on and a key is saved.
    func dualReviewer(for text: String = "") -> AdvancedChecker? {
        let p = policy(for: text)
        guard p.remoteMode == .cloud, let client = models.onDemandClient() else { return nil }
        // Only requested categories go into the system prompt. A new key/model/set of switches gets a new actor;
        // writing context varies per call and is part of `AdvancedChecker`'s cache key (except personal dictionary).
        let identity = models.onDemandIdentity + "|" + p.advancedKinds.map(\.rawValue).sorted().joined(separator: ",")
            + "|rate:" + (p.includeAIRate ? "1" : "0")
        return reviewer.value(for: identity) {
            AdvancedChecker(client: client, lanes: p.power.remoteLanes, enabledKinds: p.advancedKinds,
                            includeAIRate: p.includeAIRate, identity: identity)
        }
    }

    /// The span checks that go to DeepSeek in one composed request while typing. `AdvancedChecker` covers clarity,
    /// academic, translation, long sentences and complex grammar, whether Apple or DeepSeek is the base checker, so
    /// the composition contains only the remaining DeepSeek checks. The composer is reused for the same composition,
    /// so its system prompt stays byte-identical for the session.
    private func composedReview() -> ReviewComposer? {
        guard settings.improve, policy().remoteMode == .cloud else { return nil }
        guard let client = models.onDemandClient() else { return nil }
        let candidates: [CheckID] = [.fluency, .tone, .aiStyle]
        let ids = candidates.filter { settings.isCheckOn($0) }
        let spans = ids.compactMap { SpanChecks.make($0, target: settings.targetTone) }
        guard !spans.isEmpty else { return nil }
        let identity = models.onDemandIdentity
        return composer.value(for: spans.map(\.instruction).joined() + identity) {
            ReviewComposer(checks: spans, client: client, provider: "deepseek", identity: identity)
        }
    }

    /// The writing checks a pass runs: the offline rules, and DeepSeek's span checks whenever its key is saved. The
    /// app's mode and the per-check switches are applied by `CheckRegistry`.
    func enabledChecks(onDemand: Bool) -> [any Check] {
        var registry = CheckRegistry(StandardChecks.offline())
        // Improve off: no reports or LLM style checks. Improve on: the user's enabled checks.
        var enabled = settings.improve ? settings.enabledChecks : []
        // Local Skills that fix spelling, grammar or punctuation still guard correctness with Improve off.
        if let skills {
            if settings.improve {
                skills.register(into: &registry, enabled: &enabled, settings: settings)
            } else {
                for check in skills.enabledChecks(for: settings) where !check.definition.category.isImprovement {
                    registry.register(check)
                    enabled.insert(check.descriptor.id)
                }
            }
        }
        if let c = composedReview() {
            registry.register(c)
            enabled.insert(c.descriptor.id)
        }
        let allowedProviders: Set<String> = (models.hasDeepSeek && settings.onlineChecksEnabled) ? ["deepseek"] : []
        return registry.runnable(CheckGate(enabled: enabled, appMode: settings.appMode(targetBundle()),
                                           allowedProviders: allowedProviders, onDemand: onDemand))
    }

    /// The findings of a run of the writing checks.
    typealias Found = (fixes: [ReviewFix], result: CheckRunner.Result)

    /// Those of `checks` that answer at once, without the network.
    static func local(_ checks: [any Check]) -> [any Check] { checks.filter { !$0.descriptor.privacy.leavesMac } }

    /// Runs the writing checks on `pass` and returns the findings the field can take. Nil when none is on.
    func run(_ checks: [any Check], on pass: Pass, protectBlocks: Bool) async throws -> Found? {
        guard !checks.isEmpty else { return nil }
        let p = policy(for: pass.text)
        var ctx = settings.checkContext
        ctx.domain = p.domain
        let result = try await runner.run(checks, on: CheckInput(text: pass.text, within: pass.within, protectBlocks: protectBlocks,
                                                                 context: ctx, insights: false, lanes: p.power.remoteLanes))
        return (usable(result.findings, in: pass), result)
    }

    // MARK: The user's filters

    func ignore(_ edit: Edit, in text: String) {
        var store = settings.suppressions
        store.ignoreInstance(edit, in: text)
        settings.suppressions = store
    }

    func muteRule(_ ruleID: String) {
        var store = settings.suppressions
        store.muteRule(ruleID)
        settings.suppressions = store
    }

    func muteCategory(_ category: FixCategory, in bundleID: String) {
        var store = settings.suppressions
        store.muteCategory(category, in: bundleID)
        settings.suppressions = store
    }

    /// The edits the user filters out everywhere: ignored instances, muted categories in this app, and personal dictionary.
    func userFilter(_ edits: [Edit], in text: String) -> [Edit] {
        let store = settings.suppressions
        let bundle = targetBundle()
        let muted = bundle.map { store.mutedCategories(in: $0) } ?? []
        let kept = edits.filter { edit in
            if store.shouldSuppress(edit: edit, in: text, bundleID: bundle) { return false }
            if !muted.isEmpty, muted.contains(FixClassifier.classify(edit, in: text)) { return false }
            return true
        }
        return PersonalDictionary.parse(settings.dictionaryText).filter(kept, in: text)
    }

    /// `edits` of `pass` that pass the user's filters and that the app lets anyone write.
    func usable(_ edits: [Edit], in pass: Pass) -> [Edit] {
        pass.surface.writableEdits(userFilter(edits, in: pass.text), in: pass.field, scopeLocation: pass.scopeLocation)
    }

    private func usable(_ findings: [Finding], in pass: Pass) -> [ReviewFix] {
        guard !findings.isEmpty else { return [] }
        let store = settings.suppressions
        let bundle = targetBundle()
        let dictionary = PersonalDictionary.parse(settings.dictionaryText)
        let remote = RemoteFindingGuard(text: pass.text, options: policy(for: pass.text).options, dictionary: dictionary,
                                        alreadyValidated: true)
        let allowed = dictionary.filter(findings.compactMap(remote.allowed), in: pass.text, edit: \.edit).filter { f in
            !store.shouldSuppress(edit: f.edit, category: f.category, ruleID: f.ruleID, in: pass.text, bundleID: bundle)
        }
        let writable = pass.surface.writableEdits(allowed.map(\.edit), in: pass.field, scopeLocation: pass.scopeLocation)
        return allowed.filter { writable.contains($0.edit) }.map(\.reviewFix)
    }

    func usable(_ fixes: [AdvancedFix], in pass: Pass) -> [AdvancedFix] {
        guard !fixes.isEmpty else { return [] }
        let p = policy(for: pass.text)
        let store = settings.suppressions
        let bundle = targetBundle()
        let blocks = p.options.protectTokens ? CodeDetector.blocks(in: pass.text) : []
        let protected = p.options.protectTokens ? ProtectedTokens.ranges(in: pass.text, extra: blocks) : []
        let dictWords = PersonalDictionary.parse(settings.dictionaryText).words.sorted()
        let guarded = EditGuard.filterAdvanced(fixes, in: pass.text, policy: p, protected: protected,
                                               protectedWords: dictWords, alreadyValidated: true)
            .filter { f in
                !store.shouldSuppress(
                    edit: f.edit,
                    category: f.kind.category,
                    ruleID: "advanced:" + f.kind.rawValue,
                    in: pass.text,
                    bundleID: bundle
                )
            }
        let writable = pass.surface.writableEdits(guarded.map(\.edit), in: pass.field, scopeLocation: pass.scopeLocation)
        return guarded.filter { writable.contains($0.edit) }
    }

    /// Converts the large model's (`AdvancedChecker`) `ai_rate` into an `AIRateNote` with sentence ranges and risk
    /// levels: the model's own score and sentences, within `AIRateScale` (no rate for short text, no “strong” unless
    /// the local signals point the same way, and nothing above them without a sentence that is in the text).
    static func aiRateNote(_ rate: AIRate?, in checked: String, domain: WritingDomain = .general) -> AIRateNote? {
        guard let rate, AIRateScale.isLongEnough(checked) else { return nil }
        let ns = checked as NSString
        let local = AIStyleSignals.analyse(checked, domain: domain)
        let ranges = rate.sentences.filter { $0.location >= 0 && $0.length > 0 && NSMaxRange($0) <= ns.length }
        let llmScore = AIRateScale.supported(AIRateScale.capped(min(100, max(0, rate.score)), local: local),
                                             quoted: !ranges.isEmpty, local: local)
        guard llmScore >= AIRateScale.highlightFrom, !ranges.isEmpty else {
            return AIRateNote(score: llmScore, sentences: [], highlights: [])
        }
        let level: AIStyleSignals.SentenceRiskLevel = llmScore >= AIRateScale.strongFrom ? .high : .medium
        let highlights = ranges.map { r in
            AIRateNote.Highlight(range: r, sentence: ns.substring(with: r), level: level, score: llmScore)
        }
        return AIRateNote(score: llmScore, sentences: highlights.map(\.sentence), highlights: highlights)
    }

    // MARK: Following an open review

    /// DeepSeek's review or a writing check of the open review is still to answer.
    var isFollowing: Bool { follow.running > 0 }

    /// After a pass of the open review `target`: DeepSeek's review and the writing checks of the same text, merged in
    /// when they answer, the ones on this Mac first. `cloud` and `found` are the review and the run of all writing checks
    /// when they're already running. `localShown`: the review opened with the local findings in it.
    /// `asked`: the user started the check, so every failure is told; `onUnfinished`: part of DeepSeek's answer is missing.
    func follow(_ pass: Pass, target: ReviewFollowTarget, cloud: Task<AdvancedChecker.Result, Error>? = nil,
                found: Task<Found?, Error>? = nil, localShown: Bool = false, asked: Bool = false,
                onUnfinished: (() -> Void)? = nil) {
        reviewTask?.cancel()
        reviewTask = nil
        checksTask?.cancel()
        checksTask = nil
        follow = (follow.id + 1, 0)
        let id = follow.id
        var told = false
        /// One of the two is through. At most one message about it, the most telling one.
        func answered(unfinished: Bool = false, error: Error? = nil) {
            guard follow.id == id else { return }
            if let error {
                told = true
                cloudReviewFailed(error, near: target.errorAnchor(), asked: asked)
            } else if unfinished, !told {
                told = true
                onUnfinished?()
            }
            follow.running -= 1
            if follow.running == 0 { target.ended() }
        }

        if policy(for: pass.text).remoteMode == .cloud,
           let run = cloud ?? dualReviewer(for: pass.text).map({ r in
               let context = advancedContext(for: pass.text)
               return Task { try await r.check(pass.text, within: pass.within, context: context) }
           }) {
            follow.running += 1
            reviewTask = Task { @MainActor in
                do {
                    let result = try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
                    guard !Task.isCancelled, target.isActive() else { return }
                    self.merge(result, of: pass, into: target)
                    answered(unfinished: result.failed > 0)
                } catch {
                    guard !Task.isCancelled else { return }
                    answered(error: Self.isCancellation(error) ? nil : error)
                }
            }
        } else {
            cloud?.cancel()
        }

        let checks = enabledChecks(onDemand: false)
        guard found != nil || !checks.isEmpty else {
            if follow.running == 0 { target.ended() }
            return
        }
        follow.running += 1
        let protectBlocks = pass.within == nil || pass.scopeLocation == 0
        checksTask = Task { @MainActor in
            let local = Self.local(checks)
            // Only added here: what DeepSeek found before stays until its new answer.
            if !localShown, !local.isEmpty, local.count < checks.count,
               let now = try? await self.run(local, on: pass, protectBlocks: protectBlocks), !Task.isCancelled {
                self.merge(now.fixes, of: pass, covered: [], into: target)
            }
            let all: Found?
            if let found {
                all = try? await withTaskCancellationHandler { try await found.value } onCancel: { found.cancel() }
            } else {
                all = try? await self.run(checks, on: pass, protectBlocks: protectBlocks)
            }
            guard !Task.isCancelled else { return }
            guard let (fixes, result) = all, target.isActive() else {
                answered()
                return
            }
            for (check, error) in result.errors { Log.write("check \(check): \(error)") }
            if !fixes.isEmpty || result.sent > 0 {
                Log.write("checks: \(fixes.count) fix(es), \(result.sent) request(s), \(result.failed) failed")
            }
            if localShown {
                self.merge(fixes.filter(\.isRemote), of: pass, covered: [], into: target)
            } else {
                self.merge(fixes, of: pass, covered: result.covered, into: target)
            }
            answered(unfinished: Self.isUnfinished(result))
        }
    }

    /// A check that asks DeepSeek got no answer, or not for all of the text.
    static func isUnfinished(_ r: CheckRunner.Result) -> Bool { r.failed > 0 || !r.errors.isEmpty }

    private func merge(_ fixes: [ReviewFix], of pass: Pass, covered: [NSRange], into target: ReviewFollowTarget) {
        guard target.isActive(), !fixes.isEmpty || !covered.isEmpty else { return }
        target.merge("the checks changed its fix") {
            $0.list.mergeReview(fixes, source: .checks, checked: pass.text, covered: covered)
        }
    }

    private func merge(_ result: AdvancedChecker.Result, of pass: Pass, into target: ReviewFollowTarget) {
        let info = models.displayInfo
        let (fixes, rate) = reviewed(result, of: pass)
        target.merge("the cloud review changed its fix") {
            $0.list.mergeAdvanced(fixes, checked: pass.text, covered: result.covered)
            $0.aiRate = rate
            $0.reviewProvider = info.remoteProviderName
            $0.reviewModel = info.remoteModelName
        }
    }

    /// DeepSeek's review of `pass` answered: the fixes the field can take, and the AI rate.
    func reviewed(_ result: AdvancedChecker.Result, of pass: Pass) -> (fixes: [AdvancedFix], rate: AIRateNote?) {
        if result.sent > result.failed { failureNotice.requestSucceeded() }
        let fixes = usable(result.fixes, in: pass)
        let rate = Self.aiRateNote(result.aiRate, in: pass.text, domain: domain(for: pass.text))
        Log.write("cloud review: \(fixes.count) fix(es), \(result.sent) paragraph(s) sent, \(result.failed) failed"
            + (rate.map { ", AI rate \($0.score)%" } ?? ""))
        return (fixes, rate)
    }

    /// The answer of a task, or why there is none.
    enum Answer<T> {
        case answered(T)
        /// Not there by the deadline: the task is cancelled.
        case late
        case failed(Error)
    }

    static func answer<T: Sendable>(of task: Task<T, Error>, by deadline: ContinuousClock.Instant) async -> Answer<T> {
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            task.cancel()
        }
        defer { timer.cancel() }
        do {
            return .answered(try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() })
        } catch {
            return isCancellation(error) && ContinuousClock.now >= deadline ? .late : .failed(error)
        }
    }

    /// Stops running remote/check tasks when privacy, model, or engine settings change.
    func resetForSettingsChange() {
        stopRuns()
        reviewer.clear()
        composer.clear()
        if pipeline.key != models.backend()?.key { pipeline.clear() }
    }

    /// Stops what `follow` started (the review ended, or its text is gone).
    func stopRuns() {
        reviewTask?.cancel()
        reviewTask = nil
        checksTask?.cancel()
        checksTask = nil
        follow = (follow.id + 1, 0)
    }

    /// DeepSeek refused (a bad key, no balance). `asked`: the user started the check; an automatic one says it once
    /// (`CloudFailureNotice`).
    func cloudReviewFailed(_ error: Error, near anchor: CGRect? = nil, asked: Bool) {
        Log.write("cloud review failed: \(error.localizedDescription)")
        var balance: DeepSeekBalance?
        if case .loaded(let b, _) = models.balance { balance = b }
        guard failureNotice.shouldShow(identity: models.onDemandIdentity, balance: balance, asked: asked) else { return }
        messages.toast(.error, String(localized: "DeepSeek review failed: \(error.localizedDescription)"),
                       // Only true with Apple's model: otherwise the same remote model does the base check too.
                       detail: models.usingApple ? String(localized: "Basic check done on this Mac") : nil,
                       near: anchor)
    }

    /// Cancelled work (`CancellationError`, or `URLError.cancelled` from URLSession) stays silent.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// Whether a DeepSeek failure that hits every request is told: always when the user asked for the check, else once, until
/// the key, the model or the balance changes or a request succeeds.
struct CloudFailureNotice {
    private var shown: (identity: String, balance: DeepSeekBalance?)?

    mutating func shouldShow(identity: String, balance: DeepSeekBalance?, asked: Bool) -> Bool {
        let known = shown.map { $0.identity == identity && ($0.balance == nil || balance == nil || $0.balance == balance) } ?? false
        // A balance that wasn't known when the failure was shown is the one it was shown for.
        shown = (identity, balance ?? (known ? shown?.balance : nil))
        return asked || !known
    }

    mutating func requestSucceeded() { shown = nil }
}
