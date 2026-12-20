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
    private let runner = CheckRunner()
    private var localPipeline: CheckPipeline?
    /// The field the panel reads, as it was read.
    private var snapshot: FieldSnapshot?
    private var tasks: [DocumentModel.Job: Task<Void, Never>] = [:]
    private var jobTokens: [DocumentModel.Job: UUID] = [:]

    init(settings: AppSettings, models: ModelController, messages: MessagePresenter, skills: SkillsStore? = nil) {
        self.settings = settings
        self.models = models
        self.messages = messages
        self.skills = skills
        model.actions = DocumentModel.Actions(
            run: { [weak self] job in self?.run(job) },
            highlight: { [weak self] range in self?.highlight(range) },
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
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        jobTokens = [:]
        model.busy = []
    }

    private func show() {
        if panel == nil { panel = DocumentPanel(model: model, settings: settings) }
        panel?.place(near: snapshot?.frame)
        panel?.orderFrontRegardless()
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
        if settings.effectiveAppMode(front.bundleIdentifier) == .off {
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
        snapshot = snap
        model.reset(text: selectedText, offset: range.location, app: front.localizedName ?? "",
                    isSelection: range.length < ns.length)
        if isEmailApp || WritingDomain.detect(bundleID: front.bundleIdentifier, text: model.text) == .email {
            model.tab = .email
        }
        syncLLMInfo()
        if hasLetters { run(.offline) }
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

    private func syncLLMInfo() {
        model.hasDeepSeek = models.onDemandClient() != nil
        model.llmName = models.remoteModelName
        model.llmProvider = models.onDemandProviderName
    }

    private func proofreadCheck(for client: any Corrector) -> ProofreadCheck {
        let bundle = snapshot.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        let providerID = models.usingOllama ? "ollama" : "deepseek"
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
        let providerID = models.usingOllama ? "ollama" : "deepseek"
        switch job {
        case .offline:
            let skillChecks = skills?.enabledChecks(for: settings) ?? []
            var all: [any Check] = StandardChecks.offline() + skillChecks
            if let local = localProofreadCheck() { all.append(local) }
            replacing = Set(all.map { $0.descriptor.id })
            var enabled = settings.enabledChecks.union([.proofread])
            enabled.formUnion(skillChecks.map { $0.descriptor.id })
            checks = CheckRegistry(all).runnable(CheckGate(enabled: enabled,
                                                           appMode: .on, allowedProviders: [], onDemand: true))
        case .correctness:
            guard let c = llmClient() else { return model.needsKey(job) }
            replacing = [.proofread, .dualReview]
            checks = [proofreadCheck(for: c), DeepSeekAdvancedCheck(client: c)]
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
        jobTokens[job] = token
        model.busy.insert(job)
        model.errors[job] = nil
        tasks[job] = Task { @MainActor in
            defer { if self.jobTokens[job] == token { self.model.busy.remove(job) } }
            do {
                let r = try await runner.run(checks, on: input)
                guard !Task.isCancelled else { return }
                for i in r.insights { self.model.insights[i.check] = i }
                if !replacing.isEmpty { self.model.replaceFindings(r.findings, replacing: replacing) }
                if let first = r.errors.first { self.model.errors[job] = first.value }
                if r.failed > 0, r.insights.isEmpty { self.model.errors[job] = String(localized: "The model's answer couldn't be read. Try again.") }
                Log.write("document panel: \(job.rawValue), \(r.insights.count) insight(s), \(r.sent) request(s)")
            } catch {
                if !(error is CancellationError) { self.model.errors[job] = error.localizedDescription }
            }
        }
    }

    private func runEmailCompose() {
        syncLLMInfo()
        guard let client = llmClient() else { return model.needsKey(.emailCompose) }
        let providerID = models.usingOllama ? "ollama" : "deepseek"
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
                guard !Task.isCancelled else { return }
                guard !reply.truncated, let parsed = EmailComposeCheck.parseStructured(reply.text) else {
                    self.model.errors[.emailCompose] = String(localized: "The model's answer couldn't be read. Try again.")
                    return
                }
                self.model.emailTips = parsed.tips
                self.model.emailDrafts = parsed.drafts
                Log.write("email compose: \(parsed.drafts.count) draft(s), \(parsed.tips.count) tip(s)")
            } catch {
                if !Task.isCancelled && !(error is CancellationError) {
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
        jobTokens[.citationsFind] = token
        model.busy.insert(.citationsFind)
        model.errors[.citationsFind] = nil
        tasks[.citationsFind] = Task { @MainActor in
            defer { if self.jobTokens[.citationsFind] == token { self.model.busy.remove(.citationsFind) } }
            let r = await finder.find(query)
            guard !Task.isCancelled else { return }
            self.model.citationStyle = style
            self.model.found = r.records
            if r.records.isEmpty {
                self.model.errors[.citationsFind] = r.errors.first ?? String(localized: "Nothing found.")
            }
        }
    }

    /// Marks `range` (in the panel's text) in the field for a moment.
    func highlight(_ range: NSRange) {
        guard let snap = snapshot else { return }
        let r = NSRange(location: range.location + model.offset, length: range.length)
        guard let rects = snap.surface.lineRects(r, in: snap.text), !rects.isEmpty else {
            NSSound.beep()
            return
        }
        marker.show(rects)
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
        // Hold review keys and restore the clipboard if a paste fallback is used.
        let ok = KeyGuard.shared.holding {
            Clipboard.shared.holding {
                snap.surface.replace(pid: snap.pid, range: writeRange, original: originalText, replacement: finalReplacement,
                                     expected: snap.text, pasteOnly: false, beforeKeystroke: {})
            }
        }
        if ok {
            let expectedAfterWrite = (snap.text as NSString).replacingCharacters(in: writeRange, with: finalReplacement)
            surfaceHub?.noteOwnWrite(pid: snap.pid, element: snap.element,
                                     surface: snap.surface, expectedText: expectedAfterWrite)
            hide()
        } else {
            messages.toast(.error, String(localized: "The text couldn't be replaced in this field."), near: nil)
        }
    }
}

/// A click-through window that marks a few rects in the field for two seconds.
@MainActor
final class HighlightPanel {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ rects: [CGRect]) {
        let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }.insetBy(dx: -3, dy: -3)
        let p = panel ?? {
            let p = NSPanel(contentRect: union, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.level = .statusBar
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .transient]
            return p
        }()
        panel = p
        p.setFrame(union, display: false)
        let view = NSView(frame: NSRect(origin: .zero, size: union.size))
        view.wantsLayer = true
        for r in rects {
            let l = CALayer()
            l.frame = r.offsetBy(dx: -union.minX, dy: -union.minY).insetBy(dx: -2, dy: -1)
            l.cornerRadius = 3
            l.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.35).cgColor
            l.borderColor = NSColor.systemOrange.withAlphaComponent(0.8).cgColor
            l.borderWidth = 1
            view.layer?.addSublayer(l)
        }
        p.contentView = view
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    func hide() { panel?.orderOut(nil) }
}

/// The non-activating side panel: the keyboard stays in the app being written in until the user clicks a field of
/// the panel.
final class DocumentPanel: NSPanel {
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

    /// At the right edge of the screen the field is on.
    func place(near field: CGRect?) {
        let screen = field.flatMap { f in NSScreen.screens.first { $0.frame.intersects(f) } } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        setFrame(NSRect(x: vf.maxX - frame.width - 16, y: vf.maxY - frame.height - 16, width: frame.width, height: frame.height),
                 display: false)
    }
}
