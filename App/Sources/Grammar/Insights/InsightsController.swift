import AppKit
import GrammarChecks
import GrammarCore
import GrammarServices
import SwiftUI

/// The document panel (⌃⌥D): what the checks say about the focused field's text as a whole. Offline insights
/// (readability, citations) appear at once; everything that sends text anywhere runs only on a button press, and
/// says where it goes. Clicking a highlighted sentence marks it in the field (`TextSurface.lineRects`).
@MainActor
final class InsightsController {
    let settings: AppSettings
    private let models: ModelController
    private let messages: MessagePresenter
    private let skills: SkillsStore?
    weak var surfaceHub: ActiveSurfaceHub?
    let model = DocumentModel()
    private var panel: DocumentPanel?
    private let marker = HighlightPanel()
    private let aiOverlay = AIRiskOverlay()
    private let runner = CheckRunner()
    private var localPipeline: CheckPipeline?
    private var advancedChecker: AdvancedChecker?
    private var advancedCheckerKey = ""
    /// The field the panel reads, as it was read.
    private var snapshot: FieldSnapshot?
    private var tasks: [DocumentModel.Job: Task<Void, Never>] = [:]
    private var jobTokens: [DocumentModel.Job: UUID] = [:]
    private var readGeneration: UInt64 = 0

    init(settings: AppSettings, models: ModelController, messages: MessagePresenter, skills: SkillsStore? = nil,
         surfaceHub: ActiveSurfaceHub? = nil) {
        self.settings = settings
        self.models = models
        self.messages = messages
        self.skills = skills
        self.surfaceHub = surfaceHub
        model.actions = DocumentModel.Actions(
            run: { [weak self] job in self?.run(job) },
            highlight: { [weak self] range in self?.highlight(range) },
            highlightRisk: { [weak self] range, level in self?.highlight(range, risk: level) },
            syncAIHighlights: { [weak self] in self?.syncAIHighlights() },
            reread: { [weak self] in self?.read() },
            findCitations: { [weak self] q in self?.findCitations(q) },
            applyParaphrase: { [weak self] text in self?.applyParaphrase(text) },
            copy: { s in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
            })
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// ⌃⌥D: shows the panel for the focused field, or hides it.
    func toggle() {
        if isVisible {
            hide()
            return
        }
        guard read() else { return }
        show()
    }

    func hide() {
        panel?.orderOut(nil)
        marker.hide()
        aiOverlay.hide()
        cancelAllJobs()
    }

    private func cancelAllJobs() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        jobTokens = [:]
        model.busy = []
    }

    private func show() {
        if panel == nil {
            let p = DocumentPanel(model: model, settings: settings)
            p.onClose = { [weak self] in
                self?.hide()
            }
            panel = p
        }
        panel?.place(near: snapshot?.frame)
        panel?.orderFrontRegardless()
        maybeAutoRunAIRate()
        syncAIHighlights()
    }

    /// Reads the focused field (the selection if there is one) and runs the offline insights. False when nothing
    /// can be read (a toast says why).
    @discardableResult
    func read() -> Bool {
        guard AX.isTrusted(prompt: false) else {
            messages.showAccessibilityMissing()
            return false
        }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
            // The panel is in front of nothing new (a click in it): keep the last read.
            return snapshot != nil
        }
        if settings.appMode(front.bundleIdentifier) == .off {
            messages.toast(.info, String(localized: "Grammar is off in \(front.localizedName ?? "this app")."), near: nil)
            return false
        }
        let snap: FieldSnapshot
        do { snap = try AX.snapshot(pid: front.processIdentifier) } catch {
            messages.showSnapshotError(error, appName: front.localizedName)
            return false
        }
        let ns = snap.text as NSString
        let range = snap.selection.flatMap { $0.length > 0 && NSMaxRange($0) <= ns.length ? $0 : nil }
            ?? NSRange(location: 0, length: ns.length)
        let selectedText = ns.substring(with: range)
        let isEmailApp = front.bundleIdentifier.map { AppRules.emailApps.contains($0) } ?? false
        let hasLetters = selectedText.rangeOfCharacter(from: .letters) != nil
        // Allow opening the Email assistant even in a blank compose/reply window so users can paste a received email.
        guard hasLetters || isEmailApp else { return false }
        cancelAllJobs()
        readGeneration &+= 1
        snapshot = snap
        let detectedDomain = WritingDomain.detect(bundleID: front.bundleIdentifier, text: selectedText)
        model.reset(text: selectedText, offset: range.location, app: front.localizedName ?? "",
                    isSelection: range.length < ns.length, domain: detectedDomain)
        if isEmailApp || detectedDomain == .email {
            model.tab = .email
        }
        syncLLMInfo()
        if hasLetters { run(.offline) }
        maybeAutoRunAIRate()
        syncAIHighlights()
        return true
    }

    // MARK: Jobs

    private func context() -> CheckContext {
        var ctx = settings.checkContext
        let bundle = snapshot.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        ctx.domain = WritingDomain.detect(bundleID: bundle, text: model.text)
        return ctx
    }

    private func llmClient() -> (any RemoteChatClient)? { models.onDemandClient() }

    private func cachedAdvancedChecker(for client: any RemoteChatClient) -> AdvancedChecker {
        let key = "deepseek:" + settings.dualModel.id + "\n" + (models.apiKey(for: .deepSeek) ?? "")
        if let checker = advancedChecker, advancedCheckerKey == key { return checker }
        let checker = AdvancedChecker(client: client, lanes: 1, identity: key)
        advancedChecker = checker
        advancedCheckerKey = key
        return checker
    }

    /// Apple's on-device check for the Overview. It never falls back to DeepSeek: opening the panel must not send
    /// text anywhere. Where Apple's model isn't available, correctness uses the offline findings only.
    private func localProofreadCheck() -> ProofreadCheck? {
        guard models.apple.isAvailable, let corrector = AppleIntelligence.corrector() else { return nil }
        let bundle = snapshot.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        let pipeline = localPipeline ?? {
            let p = CheckPipeline(client: corrector)
            localPipeline = p
            return p
        }()
        return ProofreadCheck(pipeline: pipeline, scope: .init(maxLength: .max),
                              client: corrector, options: settings.checkOptions(for: bundle))
    }

    func syncLLMInfo() {
        model.hasDeepSeek = models.onDemandClient() != nil
        model.llmName = models.remoteModelName
        model.llmProvider = models.onDemandProviderName
    }

    /// Updates cached clients and displayed model metadata when settings or API keys change.
    func resetForSettingsChange(cancelRemote: Bool = false) {
        advancedChecker = nil
        advancedCheckerKey = ""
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
        let bundle = snapshot.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        let providerID = models.displayInfo.providerID
        return ProofreadCheck(pipeline: CheckPipeline(client: client), scope: .init(maxLength: .max), client: client,
                              options: settings.checkOptions(for: bundle), engine: .cloudLLM,
                              privacy: .sendsTo(provider: providerID))
    }

    func run(_ job: DocumentModel.Job) {
        syncLLMInfo()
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
            checks = [ParaphraseCheck(client: c, provider: providerID)]
        case .aiRate:
            guard let c = llmClient() else { return model.needsKey(job) }
            replacing = [.aiRate]
            checks = [AIJudgeCheck(client: c, provider: providerID)]
        case .originality:
            guard let c = llmClient() else { return model.needsKey(job) }
            let finder = CitationFinder.standard()
            replacing = [.aiRate]
            checks = [AIJudgeCheck(client: c, provider: providerID), LiteratureSimilarityCheck(client: c, sources: finder.sources, provider: providerID)]
        case .emailCompose:
            runEmailCompose()
            return
        case .citationsFind:
            return
        }
        tasks[job]?.cancel()
        let token = UUID()
        let generation = readGeneration
        jobTokens[job] = token
        model.busy.insert(job)
        model.errors[job] = nil
        tasks[job] = Task { @MainActor in
            defer { if self.jobTokens[job] == token { self.model.busy.remove(job) } }
            do {
                let r = try await runner.run(checks, on: input)
                guard !Task.isCancelled, self.readGeneration == generation else { return }
                let guardedFindings = self.guardRemoteFindings(r.findings, in: text, context: ctx)
                for i in r.insights { self.model.insights[i.check] = i }
                if !replacing.isEmpty { self.model.replaceFindings(guardedFindings, replacing: replacing) }
                if let first = r.errors.first { self.model.errors[job] = first.value }
                if r.failed > 0, r.insights.isEmpty { self.model.errors[job] = String(localized: "The model's answer couldn't be read. Try again.") }
                if job == .originality || job == .aiRate { self.syncAIHighlights() }
                Log.write("document panel: \(job.rawValue), \(r.insights.count) insight(s), \(r.sent) request(s)")
            } catch {
                if !(error is CancellationError), self.readGeneration == generation { self.model.errors[job] = error.localizedDescription }
            }
        }
    }

    private func guardRemoteFindings(_ findings: [Finding], in text: String, context: CheckContext) -> [Finding] {
        guard findings.contains(where: \.isRemote) else { return findings }
        let bundle = snapshot.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        let options = settings.checkOptions(for: bundle)
        let protected = options.protectTokens ? ProtectedTokens.ranges(in: text, extra: CodeDetector.blocks(in: text)) : []
        let dictWords = context.personalDictionary.words.sorted()
        let numbers = EditFilter.numberRanges(in: text)
        return findings.compactMap { finding in
            guard finding.isRemote else { return finding }
            var copy = finding
            guard let clean = EditGuard.validateSuggestion(
                copy.edit,
                category: copy.category,
                in: text,
                options: options,
                protected: protected,
                protectedWords: dictWords,
                severity: copy.severity,
                confidence: copy.confidence,
                numberRanges: numbers
            ) else { return nil }
            copy.edit = clean
            return copy
        }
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
        let hasDraft = draftInput.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
        let hasContext = received.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
        guard hasDraft || hasContext else {
            model.errors[.emailCompose] = String(localized: "Write a short draft or paste the email you're replying to.")
            return
        }
        tasks[.emailCompose]?.cancel()
        let token = UUID()
        let generation = readGeneration
        jobTokens[.emailCompose] = token
        model.busy.insert(.emailCompose)
        model.errors[.emailCompose] = nil
        tasks[.emailCompose] = Task { @MainActor in
            defer { if self.jobTokens[.emailCompose] == token { self.model.busy.remove(.emailCompose) } }
            do {
                let totalLen = draftInput.utf16.count + received.utf16.count
                let reply = try await client.complete(
                    user: check.user(input),
                    system: check.system,
                    json: true,
                    maxTokens: min(4096, max(1200, totalLen + 1200)),
                    outputLimit: max(12000, totalLen * 4 + 6000)
                )
                guard !Task.isCancelled, self.readGeneration == generation else { return }
                guard !reply.truncated, let parsed = EmailComposeCheck.parseStructured(reply.text) else {
                    self.model.errors[.emailCompose] = String(localized: "The model's answer couldn't be read. Try again.")
                    return
                }
                self.model.emailTips = parsed.tips
                self.model.emailDrafts = parsed.drafts
                Log.write("email compose: \(parsed.drafts.count) draft(s), \(parsed.tips.count) tip(s)")
            } catch {
                if !Task.isCancelled && !(error is CancellationError), self.readGeneration == generation {
                    self.model.errors[.emailCompose] = error.localizedDescription
                }
            }
        }
    }

    func findCitations(_ query: String) {
        syncLLMInfo()
        guard let client = llmClient() else { return model.needsKey(.citationsFind) }
        let finder = CitationFinder.standard(queryClient: client, providerName: models.onDemandProviderName)
        let style = settings.citationStyle ?? model.insights[.citations]?.labels.first.flatMap { l in
            CitationStyle.allCases.first { $0.title == l.name }
        } ?? .apa
        tasks[.citationsFind]?.cancel()
        let token = UUID()
        let generation = readGeneration
        jobTokens[.citationsFind] = token
        model.busy.insert(.citationsFind)
        model.errors[.citationsFind] = nil
        tasks[.citationsFind] = Task { @MainActor in
            defer { if self.jobTokens[.citationsFind] == token { self.model.busy.remove(.citationsFind) } }
            let r = await finder.find(query)
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            self.model.citationStyle = style
            self.model.found = r.records
            if r.records.isEmpty {
                self.model.errors[.citationsFind] = r.errors.first ?? String(localized: "Nothing found.")
            }
        }
    }

    /// Marks `range` (in the panel's text) in the field for a moment.
    func highlight(_ range: NSRange, risk: AIStyleSignals.SentenceRiskLevel? = nil) {
        guard let snap = snapshot else { return }
        let r = NSRange(location: range.location + model.offset, length: range.length)
        guard let rects = snap.surface.lineRects(r, in: snap.text), !rects.isEmpty else {
            NSSound.beep()
            return
        }
        marker.show(rects, risk: risk)
    }

    /// Automatically starts large-model AI-rate detection when the user views the Originality tab and a
    /// DeepSeek key is configured. Apple Intelligence is never used for AI rate.
    private func maybeAutoRunAIRate() {
        guard isVisible, model.tab == .originality,
              model.insights[.aiRate] == nil,
              model.errors[.aiRate] == nil,
              !model.busy.contains(.aiRate),
              !model.busy.contains(.originality),
              model.text.utf16.count >= AdvancedCheck.minRated,
              llmClient() != nil else { return }
        run(.aiRate)
    }

    /// Persistently highlights high/medium AI-risk sentences over the live target field while the
    /// Originality tab is open and editor highlighting is enabled.
    func syncAIHighlights() {
        maybeAutoRunAIRate()
        guard isVisible, model.tab == .originality, model.highlightAIInEditor, let snap = snapshot else {
            aiOverlay.hide()
            return
        }
        guard snap.surface.text() == snap.text else {
            aiOverlay.hide()
            return
        }
        let sentences = model.visibleAIRiskSentences
        guard !sentences.isEmpty else {
            aiOverlay.hide()
            return
        }
        let entries = sentences.map { AIHighlightLayout.Entry(range: $0.range, level: $0.level) }
        let preferredClip = snap.surface.visibleFrame() ?? snap.frame
        guard let result = AIHighlightLayout.marks(entries: entries, in: snap.text, offset: model.offset,
                                                   surface: snap.surface, clip: preferredClip) else {
            aiOverlay.hide()
            return
        }
        aiOverlay.show(result.marks, clip: result.clip)
    }

    /// Writes a paraphrase or suggested email draft over the text the panel read, only while the field still holds
    /// exactly that text. If the text contains a quoted reply thread below the draft, only the draft prefix is
    /// replaced so the quoted conversation is preserved intact.
    func applyParaphrase(_ replacement: String) {
        guard let snap = snapshot else { return }
        guard !AX.secureInputIsOn,
              snap.surface.text() == snap.text,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == snap.pid else {
            messages.toast(.info, String(localized: "The field changed. Read it again before replacing."), near: nil)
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
            messages.toast(.error, String(localized: "The text couldn't be replaced in this field."), near: nil)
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
