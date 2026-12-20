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

    /// The review findings are merged into (set once, when the app is put together).
    weak var review: ReviewPresenting?

    private let settings: AppSettings
    private let models: ModelController
    private let messages: MessagePresenter
    /// Editable rule sets from Settings › Skills. Nil in isolated tests that do not install a skill folder.
    private let skills: SkillsStore?
    /// The bundle ID of the app checks run in.
    private let targetBundle: () -> String?

    private var pipeline: CheckPipeline?
    private var pipelineKey = ""
    /// Dual mode's cloud review (DeepSeek, `AdvancedChecker`) and the model and key it was made for.
    private var reviewer: AdvancedChecker?
    private var reviewerKey = ""
    /// The composed DeepSeek review of the span checks and what it was composed of (`composedReview`).
    private var composer: ReviewComposer?
    private var composerKey = ""
    private let runner = CheckRunner()
    /// The cloud review and the writing checks running now (one of each: a newer pass cancels the older).
    private var reviewTask: Task<Void, Never>?
    private var checksTask: Task<Void, Never>?
    /// A review error was shown in this session: while typing it isn't shown again on every pass.
    private var reviewErrorShown = false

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
    /// True when the active backend is private self-hosted Ollama (loopback or LAN).
    var usingOllama: Bool { models.usingOllama }

    /// The shared pipeline for the backend's model; a different model starts with an empty cache.
    func pipeline(for b: CheckBackend) -> CheckPipeline {
        if let p = pipeline, pipelineKey == b.key { return p }
        let p = CheckPipeline(client: b.corrector)
        let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, isOllama: models.usingOllama)
        if let lanes = b.lanes, lanes > 1 {
            let effectiveLanes = min(lanes, power.pipelineLanes)
            if effectiveLanes > 1 { Task { await p.setMaxConcurrentRequests(effectiveLanes) } }
        }
        pipeline = p
        pipelineKey = b.key
        return p
    }

    /// `p` is still the pipeline of the model in use.
    func isCurrent(_ p: CheckPipeline) -> Bool { p === pipeline }

    /// Unified resolved policy for the active app and current text.
    private func policy(for text: String = "") -> WritingPolicy {
        settings.policy(
            for: targetBundle(),
            text: text,
            ollamaUsable: models.usingOllama,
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

    /// Dual-mode reviewer: private self-hosted Ollama runs when explicitly enabled; public cloud DeepSeek runs
    /// only when `onlineChecksEnabled` is on and a key is saved.
    func dualReviewer(for text: String = "") -> AdvancedChecker? {
        let p = policy(for: text)
        guard p.remoteMode != .off, let client = models.onDemandClient() else { return nil }
        let m = settings.dualModel
        let kinds = p.advancedKinds
        let includeAIRate = p.includeAIRate
        // Only requested categories go into the system prompt. A new key/model/set of switches gets a new actor;
        // writing context varies per call and is part of `AdvancedChecker`'s cache key (except personal dictionary).
        let modelIdentity = models.usingOllama
            ? "ollama:" + (models.ollamaIdentity ?? models.effectiveOllamaModel)
            : "deepseek:" + m.id + "\n" + (models.apiKey(for: .deepSeek) ?? "")
        let identity = modelIdentity + "|" + kinds.map(\.rawValue).sorted().joined(separator: ",")
            + "|rate:" + (includeAIRate ? "1" : "0")
        let storageKey = identity
        if let r = reviewer, reviewerKey == storageKey { return r }
        let r = AdvancedChecker(
            client: client, lanes: p.power.remoteLanes,
            enabledKinds: kinds, includeAIRate: includeAIRate, identity: identity)
        reviewer = r
        reviewerKey = storageKey
        return r
    }

    /// The span checks that go to DeepSeek in one composed request while typing. `AdvancedChecker` covers clarity,
    /// academic, translation, long sentences and complex grammar, whether Apple or DeepSeek is the base checker, so
    /// the composition contains only the remaining DeepSeek checks. The composer is reused for the same composition,
    /// so its system prompt stays byte-identical for the session.
    private func composedReview() -> ReviewComposer? {
        guard settings.improve, policy().remoteMode != .off else { return nil }
        guard let client = models.onDemandClient() else { return nil }
        let candidates: [CheckID] = [.fluency, .tone, .aiStyle]
        let ids = candidates.filter { settings.isCheckOn($0) }
        let spans = ids.compactMap { SpanChecks.make($0, target: settings.targetTone) }
        guard !spans.isEmpty else { return nil }
        let provider = models.usingOllama ? "ollama" : "deepseek"
        let modelIdentity = models.usingOllama
            ? "ollama:" + (models.ollamaIdentity ?? models.effectiveOllamaModel)
            : "deepseek:" + settings.dualModel.id + "\n" + (models.apiKey(for: .deepSeek) ?? "")
        let compositionKey = spans.map { $0.instruction }.joined() + modelIdentity
        if let c = composer, composerKey == compositionKey { return c }
        let c = ReviewComposer(checks: spans, client: client, provider: provider, identity: modelIdentity)
        composer = c
        composerKey = compositionKey
        return c
    }

    /// The writing checks a pass runs: the offline rules, and DeepSeek's span checks whenever its key is saved. The
    /// app's mode and the per-check switches are applied by `CheckRegistry`.
    func enabledChecks(onDemand: Bool) -> [any Check] {
        var registry = CheckRegistry(StandardChecks.offline())
        // Improve off: no reports or LLM style checks. Improve on: the user's enabled checks.
        var enabled = settings.improve ? settings.enabledChecks : []
        // Local Skills that fix spelling, grammar or punctuation still guard correctness with Improve off.
        for check in skills?.enabledChecks(for: settings) ?? []
        where settings.improve || !check.definition.category.isImprovement {
            registry.register(check)
            enabled.insert(check.descriptor.id)
        }
        if let c = composedReview() {
            registry.register(c)
            enabled.insert(c.descriptor.id)
        }
        let allowedProviders: Set<String> = models.usingOllama
            ? ["ollama"]
            : (!settings.ollamaEnabled && models.hasDeepSeek && settings.onlineChecksEnabled ? ["deepseek"] : [])
        return registry.runnable(CheckGate(enabled: enabled, appMode: settings.effectiveAppMode(targetBundle()),
                                           allowedProviders: allowedProviders, onDemand: onDemand))
    }

    /// Runs the writing checks on `pass` and returns the findings the field can take. Nil when none is on.
    func run(_ checks: [any Check], on pass: Pass, protectBlocks: Bool) async throws -> (fixes: [ReviewFix], result: CheckRunner.Result)? {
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
        return PersonalDictionary.parse(settings.dictionaryText).filter(kept)
    }

    /// `edits` of `pass` that pass the user's filters and that the app lets anyone write.
    func usable(_ edits: [Edit], in pass: Pass) -> [Edit] {
        pass.surface.writableEdits(userFilter(edits, in: pass.text), in: pass.field, scopeLocation: pass.scopeLocation)
    }

    private func usable(_ findings: [Finding], in pass: Pass) -> [ReviewFix] {
        let p = policy(for: pass.text)
        let store = settings.suppressions
        let bundle = targetBundle()
        let dict = PersonalDictionary.parse(settings.dictionaryText)
        let dictWords = dict.words.sorted()
        let protected = p.options.protectTokens ? ProtectedTokens.ranges(in: pass.text) : []
        let allowed: [Finding] = findings.compactMap { finding in
            var f = finding
            if f.isRemote {
                guard let clean = EditGuard.validateSuggestion(
                    f.edit,
                    category: f.category,
                    in: pass.text,
                    options: p.options,
                    protected: protected,
                    protectedWords: dictWords,
                    severity: f.severity,
                    confidence: f.confidence
                ) else { return nil }
                f.edit = clean
            }
            guard !store.shouldSuppress(edit: f.edit, category: f.category, ruleID: f.ruleID, in: pass.text, bundleID: bundle),
                  !dict.filter([f.edit]).isEmpty else { return nil }
            return f
        }
        let writable = pass.surface.writableEdits(allowed.map(\.edit), in: pass.field, scopeLocation: pass.scopeLocation)
        return allowed.filter { writable.contains($0.edit) }.map(\.reviewFix)
    }

    func usable(_ fixes: [AdvancedFix], in pass: Pass) -> [AdvancedFix] {
        let p = policy(for: pass.text)
        let store = settings.suppressions
        let bundle = targetBundle()
        let protected = p.options.protectTokens ? ProtectedTokens.ranges(in: pass.text) : []
        let dictWords = PersonalDictionary.parse(settings.dictionaryText).words.sorted()
        let guarded = EditGuard.filterAdvanced(fixes, in: pass.text, policy: p, protected: protected, protectedWords: dictWords)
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

    static func aiRateNote(_ rate: AIRate?, in checked: String, domain: WritingDomain = .general) -> AIRateNote? {
        guard let rate else { return nil }
        let ns = checked as NSString
        // Use the same calibrated two-layer blend as the document panel: local stylometric signals + remote judge,
        // with anti-hallucination, short-text, and academic-domain calibration.
        let local = AIStyleSignals.analyse(checked, domain: domain)
        let blended = AIJudgeCheck.calibratedBlend(local: local, judge: rate.score, confidence: 0.55, domain: domain)
        var ranges = rate.sentences.filter { NSMaxRange($0) <= ns.length }
        if ranges.isEmpty {
            ranges = Array(local.flaggedSentences.prefix(4)).filter { NSMaxRange($0) <= ns.length }
        }
        return AIRateNote(score: blended, sentences: ranges.map { ns.substring(with: $0) })
    }

    // MARK: Following an open review

    /// A new review starts: its first cloud error is shown again.
    func reviewStarts() { reviewErrorShown = false }

    /// After a pass of the open review `id`: DeepSeek's review and the writing checks of the same text, merged in
    /// when they answer. `cloud` is the review when it is already running, `skipCloud` when it already answered.
    func follow(_ pass: Pass, session id: Int, onDemand: Bool = false, cloud: Task<AdvancedChecker.Result, Error>? = nil,
                skipCloud: Bool = false) {
        if !skipCloud, let run = cloud ?? dualReviewer(for: pass.text).map({ r in
            let context = advancedContext(for: pass.text)
            return Task { try await r.check(pass.text, within: pass.within, context: context) }
        }) {
            followCloud(run, pass: pass, session: id)
        }
        let checks = enabledChecks(onDemand: onDemand)
        guard !checks.isEmpty else { return }
        checksTask?.cancel()
        checksTask = Task { @MainActor in
            guard let (fixes, result) = try? await self.run(checks, on: pass, protectBlocks: pass.within == nil || pass.scopeLocation == 0),
                  !Task.isCancelled else { return }
            for (check, error) in result.errors { Log.write("check \(check): \(error)") }
            guard self.review?.session?.id == id else { return }
            if !fixes.isEmpty || result.sent > 0 {
                Log.write("checks: \(fixes.count) fix(es), \(result.sent) request(s), \(result.failed) failed")
            }
            self.review?.merge(into: id, why: "the checks changed its fix") {
                $0.list.mergeReview(fixes, source: .checks, checked: pass.text, covered: result.covered)
            }
        }
    }

    private func followCloud(_ run: Task<AdvancedChecker.Result, Error>, pass: Pass, session id: Int) {
        let providerName = models.remoteProviderName
        let modelName = models.remoteModelName
        reviewTask?.cancel()
        reviewTask = Task { @MainActor in
            let result: AdvancedChecker.Result
            do {
                result = try await withTaskCancellationHandler { try await run.value } onCancel: { run.cancel() }
            } catch {
                guard !Task.isCancelled, !Self.isCancellation(error) else { return }
                self.cloudReviewFailed(error)
                return
            }
            guard !Task.isCancelled, self.review?.session?.id == id else { return }
            let fixes = self.usable(result.fixes, in: pass)
            let rate = Self.aiRateNote(result.aiRate, in: pass.text, domain: self.domain(for: pass.text))
            Self.log(result, fixes: fixes.count, rate: rate)
            self.review?.merge(into: id, why: "the cloud review changed its fix") {
                $0.list.mergeAdvanced(fixes, checked: pass.text, covered: result.covered)
                if let rate { $0.aiRate = rate }
                $0.reviewProvider = providerName
                $0.reviewModel = modelName
            }
        }
    }

    /// Stops running remote/check tasks when privacy or engine settings change.
    func resetForSettingsChange() {
        stopRuns()
        reviewer = nil
        reviewerKey = ""
        composer = nil
        composerKey = ""
    }

    /// Stops what `follow` started (the review ended, or its text is gone).
    func stopRuns() {
        reviewTask?.cancel()
        reviewTask = nil
        checksTask?.cancel()
        checksTask = nil
    }

    func cloudReviewFailed(_ error: Error) {
        Log.write("cloud review failed: \(error.localizedDescription)")
        guard !reviewErrorShown else { return }
        reviewErrorShown = true
        messages.toast(.error, String(localized: "Remote review failed: \(error.localizedDescription)"),
                       // Only true with Apple's model: otherwise the same remote model does the base check too.
                       detail: models.usingApple ? String(localized: "Spelling and grammar are still checked on this Mac") : nil,
                       near: review?.session?.snapshot.frame)
    }

    static func log(_ result: AdvancedChecker.Result, fixes: Int, rate: AIRateNote?) {
        Log.write("cloud review: \(fixes) fix(es), \(result.sent) paragraph(s) sent, \(result.failed) failed"
            + (rate.map { ", AI rate \($0.score)%" } ?? ""))
    }

    /// Cancelled work (`CancellationError`, or `URLError.cancelled` from URLSession) stays silent.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
