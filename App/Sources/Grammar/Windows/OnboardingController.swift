import AppKit
import GrammarCore

/// The onboarding window (PLAN §7 Phase 1): shown on the first launch or from the right-click menu (Welcome Guide…).
@MainActor
final class OnboardingController {
    struct Actions {
        var grantAccess: () -> Void
        var openSettings: (SettingsPane) -> Void
        /// Before the window opens: whatever of Grammar's floats over other apps goes.
        var clearScreen: () -> Void
        /// The window closed: the keyboard goes back to the app the user was in.
        var closed: () -> Void
    }

    private let settings: AppSettings
    private let models: ModelController
    private let updates: UpdateController
    private let actions: Actions
    private var window: OnboardingWindowController?

    init(settings: AppSettings, models: ModelController, updates: UpdateController, actions: Actions) {
        self.settings = settings
        self.models = models
        self.updates = updates
        self.actions = actions
    }

    var isVisible: Bool { window?.isVisible == true }

    /// A review in progress ends first, as for Settings.
    func show() {
        actions.clearScreen()
        let w = window ?? makeWindow()
        window = w
        if !w.isVisible {
            w.model.step = .welcome
            w.model.tryState = .idle
        }
        w.model.launchAtLogin = LoginItem.isOn
        refresh()
        w.show()
        Log.write("onboarding: shown")
    }

    /// Access was just allowed: back to the page that asked for it.
    func accessAllowed() {
        if let w = window, w.isVisible, w.model.step == .access { w.bringForward() }
    }

    /// Keeps the pages in step with the permission and the models.
    func refresh() {
        guard let m = window?.model else { return }
        let trusted = AccessibilityAccess.isTrusted(prompt: false)
        if m.trusted != trusted { m.trusted = trusted }
        if m.hasKey != models.hasDeepSeek { m.hasKey = models.hasDeepSeek }
        if m.appleModel != models.apple { m.appleModel = models.apple }
        let engine: OnboardingEngine
        if models.usingApple, AppleIntelligence.canRun {
            engine = .ready(model: AppleModel.displayName, cloud: false)
        } else if models.hasDeepSeek, settings.onlineChecksEnabled {
            engine = .ready(model: settings.cloudModel.name, cloud: true)
        } else {
            engine = .unavailable(AppleModel.unavailableMessage(models.apple == .available ? .osTooOld : models.apple)
                                  + " " + String(localized: "Or add a DeepSeek key in Settings › Models."))
        }
        if m.engine != engine { m.engine = engine }
    }

    private func makeWindow() -> OnboardingWindowController {
        let model = OnboardingModel(updates: updates)
        model.actions = OnboardingActions(
            openAccessibility: { [weak self, weak model] in
                model?.askedForAccess = true
                self?.actions.grantAccess()
            },
            revealApp: { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) },
            openAppleSettings: { AppleIntelligence.openSettings() },
            saveKey: { [weak self] key in self?.models.saveKey(key, for: .deepSeek) },
            openSettings: { [weak self] pane in self?.actions.openSettings(pane) },
            tryCheck: { [weak self] text in
                guard let self else { return [] }
                return try await self.tryCheck(text)
            },
            openPractice: { [weak self] in self?.openPractice() },
            setLaunchAtLogin: { [weak model] on in
                defer { model?.launchAtLogin = LoginItem.isOn }
                return LoginItem.set(on)
            },
            finish: { [weak self] in
                self?.settings.onboardingDone = true
                self?.window?.close()
            })
        let w = OnboardingWindowController(model: model, settings: settings)
        w.onClose = { [weak self, weak model] byUser in
            guard let self else { return }
            let step = model?.step ?? .welcome
            // Quitting with the window open doesn't count: the next launch shows it again.
            guard byUser else {
                Log.write("onboarding: app quit at step \(step)")
                return
            }
            // Closed early counts too: the next launch doesn't show it again (the menu has Welcome Guide…).
            Log.write(self.settings.onboardingDone ? "onboarding: done" : "onboarding: closed at step \(step)")
            if !self.settings.onboardingDone { self.settings.onboardingDone = true }
            self.actions.closed()
        }
        return w
    }

    // MARK: Try it

    /// Checks a sample text with the current model and settings, outside any field.
    private func tryCheck(_ text: String) async throws -> [Edit] {
        models.refreshApple()
        guard let backend = models.backend() else {
            throw TryError.notReady(String(localized: "Turn on Apple Intelligence or save a DeepSeek key"))
        }
        let pipeline = CheckPipeline(client: backend.corrector, options: settings.checkOptions(for: nil))
        let result = try await pipeline.check(text, scope: .init(maxLength: .max))
        Log.write("onboarding: sample checked, \(result.edits.count) fix(es)")
        return result.edits
    }

    private enum TryError: LocalizedError {
        case notReady(String)
        var errorDescription: String? {
            switch self { case .notReady(let m): m }
        }
    }

    /// Onboarding › Try it › Open in TextEdit: a practice note with a few mistakes, in Application Support
    /// (written once; opening it again keeps the user's edits).
    private func openPractice() {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Grammar").appendingPathComponent("Grammar Practice.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            let hotkey = settings.hotkey.display
            let text = """
                Click anywhere in this note and press \(hotkey). Mistakes get underlined; click one to see the fix.

                I has wrote this note to see how Grammar work. Their are a few mistake in it, and it should find them quick.

                Press Return in the popup to apply all fixes, or Shift-Return to apply just one. You can try it as many time as you like.

                """
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                Log.write("onboarding: practice note not written: \(error.localizedDescription)")
                window?.model.showMessage(.error, String(localized: "Couldn't create the practice note"))
                return
            }
        }
        guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }
}
