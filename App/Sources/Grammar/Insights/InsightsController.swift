import AppKit
import GrammarChecks
import GrammarCore
import GrammarServices
import SwiftUI

/// The document panel (⌃⌥D): what the checks say about the focused field's text as a whole. Offline insights
/// (readability, citations) appear at once; the panel's last line says where the text goes. Everything that sends text
/// runs on a button press. Clicking a highlighted sentence marks it in the field (`TextSurface.lineRects`).
@MainActor
final class InsightsController {
    let settings: AppSettings
    private let models: ModelController
    private let messages: MessagePresenter
    private let skills: SkillsStore?
    weak var surfaceHub: ActiveSurfaceHub?
    let model = DocumentModel()
    var onOpenModels: (() -> Void)?
    private var panel: DocumentPanel?
    private let marker = HighlightPanel()
    let aiHighlights = OriginalityHighlights()
    private let runner = CheckRunner()
    private var localPipeline: CheckPipeline?
    private var advancedChecker = KeyedCache<AdvancedChecker>()
    private let gate: FieldGate
    /// The field is being read.
    private var reading: Task<Void, Never>?
    /// The field the panel reads, as it was read.
    private var snapshot: FieldSnapshot?
    private(set) var tasks: [DocumentModel.Job: Task<Void, Never>] = [:]
    private var jobTokens: [DocumentModel.Job: UUID] = [:]
    private var readGeneration: UInt64 = 0
    /// A password field somewhere has the keyboard: nothing is read. Tests answer for themselves.
    var secureInputIsOn: () -> Bool = { AX.secureInputIsOn }
    /// DeepSeek, when a key is saved. Tests give their own.
    private let llmClient: () -> (any RemoteChatClient)?

    init(settings: AppSettings, models: ModelController, messages: MessagePresenter, skills: SkillsStore? = nil,
         surfaceHub: ActiveSurfaceHub? = nil, client: (() -> (any RemoteChatClient)?)? = nil) {
        llmClient = client ?? { models.onDemandClient() }
        self.settings = settings
        self.models = models
        self.messages = messages
        self.skills = skills
        self.surfaceHub = surfaceHub
        gate = FieldGate(settings: settings, messages: messages)
        model.actions = DocumentModel.Actions(
            run: { [weak self] job in self?.run(job) },
            highlight: { [weak self] range in self?.highlight(range) },
            highlightRisk: { [weak self] range, level in self?.highlight(range, risk: level) },
            syncAIHighlights: { [weak self] in self?.syncAIHighlights() },
            reread: { [weak self] in self?.startReading(thenShow: false) },
            findCitations: { [weak self] q in self?.findCitations(q) },
            applyParaphrase: { [weak self] text in self?.applyParaphrase(text) },
            copy: { s in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
                messages.toast(.success, String(localized: "Copied"), near: nil)
            },
            openModels: { [weak self] in self?.onOpenModels?() })
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// ⌃⌥D: shows the panel for the focused field, or hides it.
    func toggle() {
        if isVisible {
            hide()
            return
        }
        startReading(thenShow: true)
    }

    private func startReading(thenShow: Bool) {
        reading?.cancel()
        reading = Task {
            guard await read(opening: thenShow), !Task.isCancelled, thenShow else { return }
            show()
        }
    }

    func hide() {
        reading?.cancel()
        panel?.orderOut(nil)
        marker.hide()
        aiHighlights.hide()
        cancelAllJobs()
    }

    private func cancelAllJobs() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        jobTokens = [:]
        model.busy = []
    }

    func show() {
        if panel == nil {
            let p = DocumentPanel(model: model, settings: settings)
            p.onClose = { [weak self] in
                self?.hide()
            }
            panel = p
        }
        panel?.place(near: snapshot?.frame)
        panel?.orderFrontRegardless()
        syncAIHighlights()
    }

    /// Reads the focused field (the selection if there is one) and runs the offline insights. False when nothing
    /// can be read (a toast says why). `opening`: not a refresh of the panel that is already up.
    private func read(opening: Bool) async -> Bool {
        // The panel is in front of nothing new (a click in it): it stays on its field.
        if snapshot != nil, NSRunningApplication.current.isActive, AccessibilityAccess.isTrusted(prompt: false) {
            if !catchUp() { messages.toast(.info, String(localized: "The field can't be read any more"), near: nil) }
            return true
        }
        guard let front = gate.frontApp(whenOff: .short),
              let snap = await gate.read(front), !Task.isCancelled else { return false }
        if take(snap, opening: opening) { return true }
        messages.toast(.info, String(localized: "Nothing to check"), near: snap.frame)
        return false
    }

    /// The panel is about `snap` from now on. False when it holds nothing to work on.
    func take(_ snap: FieldSnapshot, opening: Bool) -> Bool {
        let ns = snap.text as NSString
        let range = snap.selection.flatMap { $0.length > 0 && NSMaxRange($0) <= ns.length ? $0 : nil }
            ?? NSRange(location: 0, length: ns.length)
        let text = ns.substring(with: range)
        let isEmailApp = snap.bundleID.map { AppRules.emailApps.contains($0) } ?? false
        // Allow opening the Email assistant even in a blank compose/reply window so users can paste a received email.
        guard isEmailApp || text.rangeOfCharacter(from: .letters) != nil else { return false }
        if opening, isEmailApp || WritingDomain.detect(bundleID: snap.bundleID, text: text) == .email { model.tab = .email }
        load(snap, range: range, opening: opening)
        return true
    }

    /// Shows `range` of `snap` in the panel, without what was found in the text before it.
    private func load(_ snap: FieldSnapshot, range: NSRange, opening: Bool) {
        cancelAllJobs()
        readGeneration &+= 1
        snapshot = snap
        let ns = snap.text as NSString
        model.reset(text: ns.substring(with: range), offset: range.location, app: snap.app?.localizedName ?? "",
                    isSelection: range.length < ns.length, keepsInput: !opening)
        syncLLMInfo()
        if model.text.rangeOfCharacter(from: .letters) != nil { run(.offline) }
        syncAIHighlights()
    }

    /// Before the text is used: the panel takes what the field holds now, when that isn't what it read. False when the
    /// field can't be read any more.
    private func catchUp() -> Bool {
        guard let snap = snapshot, !secureInputIsOn(), !snap.surface.isSecure, let now = snap.surface.text() else { return false }
        guard let change = TextChange.between(snap.text, now) else { return true }
        var range = NSRange(location: model.offset, length: (model.text as NSString).length)
        if NSMaxRange(change.range) <= range.location, range.location > 0 {
            range.location += change.delta
        } else if change.range.location <= NSMaxRange(range) {
            let start = min(range.location, change.range.location)
            range = NSRange(location: start, length: max(NSMaxRange(range), NSMaxRange(change.range)) + change.delta - start)
        }
        Log.write("document panel: the field changed; the new text is used")
        load(FieldSnapshot(surface: snap.surface, pid: snap.pid, text: now, selection: nil, frame: snap.surface.frame()),
             range: range, opening: false)
        return true
    }

    /// `job` may send the panel's text: there is a key, and the text is what the field holds now. Else it says why not.
    private func ready(_ job: DocumentModel.Job) -> Bool {
        guard llmClient() != nil else {
            model.needsKey(job)
            return false
        }
        guard catchUp() else {
            model.errors[job] = String(localized: "The field can't be read any more")
            return false
        }
        return true
    }

    // MARK: Jobs

    private func context() -> CheckContext {
        var ctx = settings.checkContext
        let bundle = snapshot?.bundleID
        ctx.domain = WritingDomain.detect(bundleID: bundle, text: model.text)
        return ctx
    }

    private func cachedAdvancedChecker(for client: any RemoteChatClient) -> AdvancedChecker {
        let identity = models.onDemandIdentity
        return advancedChecker.value(for: identity) { AdvancedChecker(client: client, lanes: 1, identity: identity) }
    }

    /// Apple's on-device check for the Overview. It never falls back to DeepSeek: opening the panel must not send
    /// text anywhere. Where Apple's model isn't available, correctness uses the offline findings only.
    private func localProofreadCheck() -> ProofreadCheck? {
        guard models.apple.isAvailable, let corrector = AppleIntelligence.corrector() else { return nil }
        let bundle = snapshot?.bundleID
        let pipeline = localPipeline ?? {
            let p = CheckPipeline(client: corrector)
            localPipeline = p
            return p
        }()
        return ProofreadCheck(pipeline: pipeline, scope: .init(maxLength: .max),
                              client: corrector, options: settings.checkOptions(for: bundle))
    }

    func syncLLMInfo() {
        model.hasDeepSeek = llmClient() != nil
        model.llmName = models.remoteModelName
        model.llmProvider = models.onDemandProviderName
    }

    /// Updates cached clients and displayed model metadata when settings or API keys change.
    func resetForSettingsChange(cancelRemote: Bool = false) {
        advancedChecker.clear()
        if cancelRemote {
            for (job, task) in tasks where job != .offline {
                task.cancel()
                tasks[job] = nil
                jobTokens[job] = nil
                model.busy.remove(job)
            }
        }
        syncLLMInfo()
    }

    private func proofreadCheck(for client: any Corrector) -> ProofreadCheck {
        let bundle = snapshot?.bundleID
        let providerID = models.displayInfo.providerID
        return ProofreadCheck(pipeline: CheckPipeline(client: client), scope: .init(maxLength: .max), client: client,
                              options: settings.checkOptions(for: bundle), engine: .cloudLLM,
                              privacy: .sendsTo(provider: providerID))
    }

    func run(_ job: DocumentModel.Job) {
        syncLLMInfo()
        if job != .offline, job != .citationsFind, !ready(job) { return }
        let text = model.text
        var ctx = context()
        if job == .paraphrase, let t = model.paraphraseTone { ctx.targetTone = t }
        let input = CheckInput(text: text, context: ctx)
        let checks: [any Check]
        var replacing = Set<CheckID>()
        let providerID = models.displayInfo.providerID
        switch job {
        case .offline:
            var all: [any Check] = StandardChecks.offline()
            if let local = localProofreadCheck() { all.append(local) }
            var registry = CheckRegistry(all)
            var enabled = settings.enabledChecks.union([.proofread])
            let skillIDs = skills?.register(into: &registry, enabled: &enabled, settings: settings) ?? []
            replacing = Set(all.map { $0.descriptor.id }).union(skillIDs)
            checks = registry.runnable(CheckGate(enabled: enabled, appMode: .on, allowedProviders: [], onDemand: true))
        case .correctness:
            guard let c = llmClient() else { return model.needsKey(job) }
            replacing = [.proofread, .dualReview]
            checks = [proofreadCheck(for: c),
                      DeepSeekAdvancedCheck(client: c, provider: providerID, checker: cachedAdvancedChecker(for: c))]
        case .tone:
            guard let c = llmClient() else { return model.needsKey(job) }
            checks = [ToneDetectCheck(client: c, provider: providerID)]
        case .reader:
            guard let c = llmClient() else { return model.needsKey(job) }
            checks = [ReaderReactionsCheck(client: c, provider: providerID)]
        case .rubric:
            guard let c = llmClient() else { return model.needsKey(job) }
            checks = [RubricGraderCheck(client: c, provider: providerID)]
        case .paraphrase:
            guard let c = llmClient() else { return model.needsKey(job) }
            checks = [ParaphraseCheck(client: c, provider: providerID, levels: .bundled,
                                      isWord: { await SpellingDictionary.knows($0) })]
        case .aiRate:
            guard let c = llmClient() else { return model.needsKey(job) }
            // The answer couldn't be used, so nothing is sent.
            guard AIRateScale.isLongEnough(text) else {
                model.errors[job] = AIRateScale.tooShort
                return
            }
            replacing = [.aiRate]
            checks = [AIJudgeCheck(client: c, provider: providerID)]
        case .originality:
            guard let c = llmClient() else { return model.needsKey(job) }
            replacing = [.aiRate]
            model.errors[.aiRate] = nil
            checks = Self.originalityChecks(for: text, client: c, sources: CitationFinder.standard().sources, provider: providerID)
        case .emailCompose:
            runEmailCompose()
            return
        case .citationsFind:
            return
        }
        start(job) { isCurrent in
            let r = try await self.runner.run(checks, on: input)
            guard isCurrent() else { return }
            let findings = self.guardRemoteFindings(r.findings, in: text, context: ctx)
            for i in r.insights { self.model.insights[i.check] = i }
            if !replacing.isEmpty { self.model.replaceFindings(findings, replacing: replacing) }
            if let first = r.errors.first {
                self.model.errors[job] = first.value
            } else if let id = job.result {
                // A press never ends in silence.
                if r.insights.first(where: { $0.check == id })?.isEmpty != false {
                    self.model.errors[job] = r.sent == 0 ? String(localized: "Needs more text") : Self.unreadableReply
                }
            } else if r.failed > 0, r.insights.isEmpty {
                self.model.errors[job] = Self.unreadableReply
            }
            if job == .originality || job == .aiRate { self.syncAIHighlights() }
            Log.write("document panel: \(job.rawValue), \(r.insights.count) insight(s), \(r.sent) request(s)")
        }
    }

    /// Similarity with the literature, and the AI rate when the text is long enough for one.
    static func originalityChecks(for text: String, client: any JSONCompleting, sources: [any ScholarlySource],
                                  provider: String) -> [any Check] {
        let similarity = LiteratureSimilarityCheck(client: client, sources: sources, provider: provider)
        return AIRateScale.isLongEnough(text) ? [AIJudgeCheck(client: client, provider: provider), similarity] : [similarity]
    }

    private static let unreadableReply = String(localized: "The answer couldn't be read")

    /// Runs `work` as the panel's `job`, in place of one still running. `isCurrent` is false once the job was cancelled
    /// or the panel read another text: then its result is dropped.
    private func start(_ job: DocumentModel.Job, _ work: @escaping @MainActor (_ isCurrent: () -> Bool) async throws -> Void) {
        tasks[job]?.cancel()
        let token = UUID()
        let generation = readGeneration
        jobTokens[job] = token
        model.busy.insert(job)
        model.errors[job] = nil
        tasks[job] = Task { @MainActor in
            defer { if self.jobTokens[job] == token { self.model.busy.remove(job) } }
            let isCurrent = { !Task.isCancelled && self.readGeneration == generation }
            do {
                try await work(isCurrent)
            } catch {
                if isCurrent(), !(error is CancellationError) { self.model.errors[job] = error.localizedDescription }
            }
        }
    }

    private func guardRemoteFindings(_ findings: [Finding], in text: String, context: CheckContext) -> [Finding] {
        guard findings.contains(where: \.isRemote) else { return findings }
        let remote = RemoteFindingGuard(text: text, options: settings.checkOptions(for: snapshot?.bundleID),
                                        dictionary: context.personalDictionary, alreadyValidated: false)
        return findings.compactMap(remote.allowed)
    }

    private func runEmailCompose() {
        syncLLMInfo()
        guard let client = llmClient() else { return model.needsKey(.emailCompose) }
        let providerID = models.displayInfo.providerID
        let draftInput = model.emailContextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? model.text
            : model.emailDraftText
        let received = model.emailContextText
        let check = EmailComposeCheck(
            client: client,
            provider: providerID,
            intent: model.emailIntent,
            targetTone: model.emailTone,
            receivedEmail: received,
            variant: settings.englishVariant
        )
        let input = CheckInput(text: draftInput, context: context())
        guard check.hasEnough(input) else {
            model.errors[.emailCompose] = String(localized: "Needs a draft or the email you're replying to")
            return
        }
        start(.emailCompose) { isCurrent in
            let reply = try await check.reply(to: input)
            guard isCurrent() else { return }
            guard let parsed = reply.flatMap(EmailComposeCheck.parseStructured) else {
                self.model.errors[.emailCompose] = Self.unreadableReply
                return
            }
            self.model.emailTips = parsed.tips
            self.model.emailDrafts = parsed.drafts
            Log.write("email compose: \(parsed.drafts.count) draft(s), \(parsed.tips.count) tip(s)")
        }
    }

    func findCitations(_ query: String) {
        syncLLMInfo()
        guard let client = llmClient() else { return model.needsKey(.citationsFind) }
        let finder = CitationFinder.standard(queryClient: client, providerName: models.onDemandProviderName)
        let style = settings.citationStyle ?? model.insights[.citations]?.labels.first.flatMap { l in
            CitationStyle.allCases.first { $0.title == l.name }
        } ?? .apa
        start(.citationsFind) { isCurrent in
            let r = await finder.find(query)
            guard isCurrent() else { return }
            self.model.citationStyle = style
            self.model.found = r.records
            if r.records.isEmpty {
                self.model.errors[.citationsFind] = r.errors.first ?? String(localized: "Nothing found")
            }
        }
    }

    /// Marks `range` (in the panel's text) in the field for a moment.
    func highlight(_ range: NSRange, risk: AIStyleSignals.SentenceRiskLevel? = nil) {
        guard let snap = snapshot else { return }
        guard snap.surface.text() == snap.text else {
            messages.toast(.info, String(localized: "The text has changed"), near: nil)
            return
        }
        let r = NSRange(location: range.location + model.offset, length: range.length)
        guard let rects = snap.surface.lineRects(r, in: snap.text), !rects.isEmpty else {
            NSSound.beep()
            return
        }
        marker.show(rects, risk: risk)
    }

    /// Persistently highlights high/medium AI-risk sentences over the live target field while the
    /// Originality tab is open and editor highlighting is enabled.
    func syncAIHighlights() {
        let sentences = model.visibleAIRiskSentences
        guard isVisible, model.tab == .originality, model.highlightAIInEditor, let snap = snapshot, !sentences.isEmpty else {
            aiHighlights.hide()
            return
        }
        aiHighlights.show(.init(snapshot: snap, offset: model.offset,
                                entries: sentences.map { .init(range: $0.range, level: $0.level) }))
    }

    /// Writes a paraphrase or suggested email draft over the text the panel read, only while the field still holds
    /// exactly that text. If the text contains a quoted reply thread below the draft, only the draft prefix is
    /// replaced so the quoted conversation is preserved intact.
    func applyParaphrase(_ replacement: String) {
        guard let snap = snapshot else { return }
        guard !AX.secureInputIsOn,
              snap.surface.text() == snap.text,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == snap.pid else {
            messages.toast(.info, String(localized: "Not replaced: the text has changed"), near: nil)
            return
        }
        let split = EmailContextSplitter.split(model.text)
        let writeRange: NSRange
        let originalText: String
        let finalReplacement: String
        if model.tab == .email, !split.quotedContext.isEmpty,
           let qRange = (model.text as NSString).range(of: split.quotedContext) as NSRange?,
           qRange.location != NSNotFound {
            let prefixLen = qRange.location
            writeRange = NSRange(location: model.offset, length: prefixLen)
            originalText = (model.text as NSString).substring(with: NSRange(location: 0, length: prefixLen))
            finalReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        } else {
            writeRange = NSRange(location: model.offset, length: (model.text as NSString).length)
            originalText = model.text
            finalReplacement = replacement
        }
        let panelWindow = panel?.windowNumber
        var hidPanelForPaste = false
        let outcome = SurfaceWriteCoordinator.replace(
            in: snap.surface,
            pid: snap.pid,
            range: writeRange,
            original: originalText,
            replacement: finalReplacement,
            expected: snap.text,
            surfaceHub: surfaceHub,
            hideWindowsForPaste: { [weak self] in
                guard let self, let win = panelWindow, self.panel?.isVisible == true else { return [] }
                hidPanelForPaste = true
                self.panel?.orderOut(nil)
                return [win]
            }
        )
        if outcome.isWritten {
            hide()
        } else {
            if hidPanelForPaste { panel?.orderFrontRegardless() }
            messages.toast(.error, String(localized: "This app didn't accept the change"), near: nil)
        }
    }
}

/// The non-activating side panel: the keyboard stays in the app being written in until the user clicks a field of
/// the panel.
final class DocumentPanel: NSPanel {
    var onClose: (() -> Void)?

    init(model: DocumentModel, settings: AppSettings) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView, .utilityWindow],
                   backing: .buffered, defer: true)
        title = String(localized: "Document")
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = .floating
        isReleasedWhenClosed = false
        minSize = NSSize(width: 340, height: 420)
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        contentView = NSHostingView(rootView: DocumentPanelView(model: model, settings: settings))
    }

    override func close() {
        super.close()
        onClose?()
    }

    /// At the right edge of the screen the field is on.
    func place(near field: CGRect?) {
        let screen = field.flatMap { f in NSScreen.screens.first { $0.frame.intersects(f) } } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        setFrame(NSRect(x: vf.maxX - frame.width - 16, y: vf.maxY - frame.height - 16, width: frame.width, height: frame.height),
                 display: false)
    }
}
