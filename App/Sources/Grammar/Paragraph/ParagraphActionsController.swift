import AppKit
import Carbon
import GrammarChecks
import GrammarCore
import GrammarServices

/// The paragraph's action list and the result of the chosen action: one popup with two faces (`ParagraphActionMenu`,
/// `ParagraphResultCard`). The paragraph is sent to DeepSeek only when an action is chosen, and the field is written only
/// when the user presses Replace and it still holds exactly the text the list was opened on.
@MainActor
final class ParagraphActionsController {
    /// The popup is about to open: other popups go.
    var willOpen: (() -> Void)?
    var onClose: (() -> Void)?
    /// "Add a DeepSeek key" was pressed.
    var onOpenModels: (() -> Void)?
    /// The paragraph was replaced in the field: record own-write suppression so delayed AX events don't re-check.
    var onReplaced: ((pid_t, AXUIElement, TextSurface, String) -> Void)?
    /// The app of the paragraph is in front, and no password field has the keyboard. Tests answer for themselves.
    var mayWrite: (pid_t) -> Bool = { pid in
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !AX.secureInputIsOn
    }

    private let settings: AppSettings
    private let messages: MessagePresenter
    private let client: () -> (any JSONCompleting)?
    private let providerName: () -> String
    private let modelName: () -> String
    private let registry: ParagraphActionRegistry
    private let popup = ParagraphPopup()

    private(set) var target: ParagraphTarget?
    private(set) var face = ParagraphPopupFace.menu(selected: 0)
    private(set) var action: (any ParagraphAction)?
    /// Captured when an action starts so mid-request setting changes don't misattribute the result card.
    private var activeProvider: String?
    private var activeModel: String?
    /// Something the user should know before replacing, or why replacing failed.
    private(set) var note: String?
    /// Academic words of the shown result the user looked up: word → what the literature index answered.
    private(set) var usage: [String: String] = [:]
    /// Lookups that run or were answered. A failed one leaves, so pressing the word again asks again.
    private var lookups: [String: Task<Void, Never>] = [:]
    private let wordUsage: @Sendable (String) async throws -> WordUsage.Count
    private(set) var task: Task<Void, Never>?
    private var runID: UInt64 = 0

    init(settings: AppSettings, messages: MessagePresenter, registry: ParagraphActionRegistry = .standard,
         client: @escaping () -> (any JSONCompleting)?,
         providerName: @escaping () -> String = { CloudProvider.deepSeek.name },
         modelName: @escaping () -> String = { "" },
         wordUsage: @escaping @Sendable (String) async throws -> WordUsage.Count = { try await WordUsage().count($0) }) {
        self.settings = settings
        self.messages = messages
        self.registry = registry
        self.client = client
        self.providerName = providerName
        self.modelName = modelName
        self.wordUsage = wordUsage
        popup.onKey = { [weak self] in self?.key($0) ?? false }
        popup.onTyped = { [weak self] in self?.typed($0) }
        popup.onClickOutside = { [weak self] in self?.close() }
    }

    var isOpen: Bool { target != nil }

    func open(_ t: ParagraphTarget) {
        willOpen?()
        stop()
        target = t
        action = nil
        activeProvider = nil
        activeModel = nil
        note = nil
        face = .menu(selected: registry.actions.firstIndex { $0.unavailable(for: t.paragraph) == nil } ?? 0)
        draw()
    }

    func close() {
        guard isOpen else { return }
        stop()
        target = nil
        popup.hide()
        onClose?()
    }

    /// Another app came forward.
    func appActivated(_ pid: pid_t) {
        if let t = target, pid != t.pid, pid != getpid() { close() }
    }

    private func stop() {
        runID &+= 1
        task?.cancel()
        task = nil
        lookups.values.forEach { $0.cancel() }
        lookups = [:]
        usage = [:]
    }

    // MARK: Actions

    func run(_ a: any ParagraphAction) {
        guard let t = target, let client = client(), a.unavailable(for: t.paragraph) == nil else { return }
        stop()
        let currentRunID = runID
        action = a
        activeProvider = providerName()
        let resolvedModel = modelName()
        activeModel = resolvedModel.isEmpty ? settings.dualModel.name : resolvedModel
        note = nil
        face = .running
        draw()
        let context = settings.checkContext, paragraph = t.paragraph
        Log.write("paragraph: \(a.id), \(t.range.length) UTF-16")
        task = Task { @MainActor [weak self] in
            let face: ParagraphPopupFace
            do {
                face = .result(try await a.run(paragraph, context: context, client: client), version: 0)
            } catch {
                face = .failed(error.localizedDescription, retry: error as? ParagraphActionError != .tooShort)
            }
            guard let self, !Task.isCancelled, self.runID == currentRunID, self.target != nil else { return }
            if case .result(let r, _) = face, !r.versions.isEmpty { self.note = self.warning(t) }
            self.face = face
            self.draw()
        }
    }

    /// How often a word the rewrite added is used in scholarly works. Sends that one word, only when it is pressed.
    func lookUp(_ word: String) {
        guard lookups[word] == nil else { return }
        usage[word] = String(localized: "Looking up…")
        draw()
        let id = runID, wordUsage = wordUsage
        lookups[word] = Task { @MainActor [weak self] in
            let answer: String
            var failed = false
            do {
                let c = try await wordUsage(word)
                answer = String(localized: "\(c.works.formatted()) works in \(c.source) (\(c.scope))")
            } catch {
                answer = error.localizedDescription
                failed = true
            }
            guard let self, !Task.isCancelled, self.runID == id, self.target != nil else { return }
            if failed { self.lookups[word] = nil }
            self.usage[word] = answer
            self.draw()
        }
    }

    private func warning(_ t: ParagraphTarget) -> String? {
        if t.holdsObject { return String(localized: "Copy only: the paragraph holds a mention or an attachment") }
        if !t.surface.isOneTextRun(t.range, text: t.text) {
            return String(localized: "Replacing may remove bold, italics or links")
        }
        return nil
    }

    func back() {
        stop()
        note = nil
        face = .menu(selected: registry.actions.firstIndex { $0.id == action?.id } ?? 0)
        draw()
    }

    func show(version: Int) {
        guard case .result(let r, _) = face, r.versions.indices.contains(version) else { return }
        face = .result(r, version: version)
        draw()
    }

    func copy() {
        guard let v = version else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(v, forType: .string)
        close()
        messages.toast(.success, String(localized: "Copied"), near: nil)
    }

    private var version: String? {
        guard case .result(let r, let i) = face, r.versions.indices.contains(i) else { return nil }
        return r.versions[i]
    }

    /// Writes the shown version over the paragraph, through the surface's verified write.
    func replace() {
        guard let t = target, let new = version, !t.holdsObject else { return }
        guard mayWrite(t.pid), t.surface.text() == t.text else {
            note = String(localized: "Not replaced: the text has changed")
            return draw()
        }
        let edit = Edit(range: t.range, original: t.paragraph, replacement: new).anchored(in: t.text)
        // The popup gives the keyboard back before anything is written: a paste must reach the field.
        let window = popup.windowNumber
        popup.hide()
        SurfaceWriteCoordinator.waitUntilOffScreen([window])
        let outcome = SurfaceWriteCoordinator.replace(
            in: t.surface, pid: t.pid, range: edit.range,
            original: edit.original, replacement: edit.replacement, expected: t.text
        )
        Log.write("paragraph: \(outcome.isWritten ? "replaced" : "not written (\(outcome))")")
        if outcome.isWritten {
            let expectedAfterWrite = (t.text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            onReplaced?(t.pid, t.surface.anchor, t.surface, expectedAfterWrite)
            close()
            messages.toast(.success, String(localized: "Replaced"), near: t.surface.frame())
        } else {
            note = String(localized: "This app didn't accept the change")
            draw()
        }
    }

    // MARK: Keys

    /// A key while the popup has the keyboard. False: not one of its keys.
    func key(_ code: Int) -> Bool {
        if code == kVK_Escape { close(); return true }
        switch face {
        case .menu(let i):
            guard client() != nil else { return false }
            let n = registry.actions.count
            guard n > 0 else { return false }
            let safe = registry.actions.indices.contains(i) ? i : 0
            /// The next action that can do something with this paragraph.
            func step(_ by: Int) -> Int {
                (1...n).lazy.map { (safe + $0 * by) % n }.first {
                    registry.actions[$0].unavailable(for: target?.paragraph ?? "") == nil
                } ?? safe
            }
            switch code {
            case kVK_DownArrow: face = .menu(selected: step(1)); draw()
            case kVK_UpArrow: face = .menu(selected: step(n - 1)); draw()
            case kVK_Return, kVK_ANSI_KeypadEnter: run(registry.actions[safe])
            default: return false
            }
        case .result(_, let i):
            switch code {
            case kVK_LeftArrow: show(version: i - 1)
            case kVK_RightArrow: show(version: i + 1)
            case kVK_Return, kVK_ANSI_KeypadEnter: replace()
            default: return false
            }
        case .running, .failed:
            // ⏎ must not reach the app as a new line while the answer is on its way.
            return code == kVK_Return || code == kVK_ANSI_KeypadEnter
        }
        return true
    }

    /// Any other key: the user goes on writing. The popup closes and the key reaches the app.
    private func typed(_ event: NSEvent) {
        guard let pid = target?.pid else { return }
        close()
        event.cgEvent?.postToPid(pid)
    }

    // MARK: Drawing

    private func draw() {
        guard let t = target else { return }
        popup.show(content(t), near: t.rect)
    }

    private func content(_ t: ParagraphTarget) -> ParagraphPopupContent {
        switch face {
        case .menu(let selected):
            return .menu(ParagraphActionMenu(registry: registry, selected: selected, enabled: client() != nil, paragraph: t.paragraph,
                                             provider: providerName(),
                                             run: { [weak self] in self?.run($0) },
                                             configureModel: { [weak self] in self?.close(); self?.onOpenModels?() }))
        case .running, .failed, .result:
            let provider = activeProvider ?? providerName()
            let fallbackModel = modelName()
            let model = activeModel ?? (fallbackModel.isEmpty ? settings.dualModel.name : fallbackModel)
            return .result(ParagraphResultCard(title: action?.title ?? "", symbol: action?.symbol ?? "sparkles",
                                               working: action?.group == .rewrite ? String(localized: "Rewriting…") : String(localized: "Checking…"),
                                               original: t.paragraph, face: face, note: note, usage: usage, canReplace: !t.holdsObject,
                                               provider: provider,
                                               model: model,
                                               actions: .init(back: { [weak self] in self?.back() },
                                                              retry: { [weak self] in if let self, let a = self.action { self.run(a) } },
                                                              version: { [weak self] in self?.show(version: $0) },
                                                              copy: { [weak self] in self?.copy() },
                                                              lookUp: { [weak self] in self?.lookUp($0) },
                                                              replace: { [weak self] in self?.replace() })))
        }
    }
}
