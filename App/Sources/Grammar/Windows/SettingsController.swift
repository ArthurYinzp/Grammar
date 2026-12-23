import AppKit
import GrammarCore

/// The Settings window (design_code.md §8) and the state its panes share (`SettingsModel`). The panes' actions come in
/// through `Actions`; keys, balance and tests go to `ModelController`.
@MainActor
final class SettingsController {
    struct Actions {
        var showWelcome: () -> Void
        var showChangelog: () -> Void
        var showUpdate: () -> Void
        /// Before the window opens: whatever of Grammar's floats over other apps goes.
        var clearScreen: () -> Void
        /// A key is about to be removed: what runs with it stops.
        var willRemoveKey: () -> Void
        /// Closing Settings gives the keyboard back to the app the user was in.
        var closed: () -> Void
    }

    private let models: ModelController
    private let shortcuts: ShortcutController
    private let actions: Actions
    private let model: SettingsModel
    private let window: SettingsWindowController
    private var testTasks: [CloudProvider: Task<Void, Never>] = [:]
    private var testTokens: [CloudProvider: UUID] = [:]

    deinit {
        testTasks.values.forEach { $0.cancel() }
    }

    init(settings: AppSettings, models: ModelController, shortcuts: ShortcutController,
         skills: SkillsStore, updates: UpdateController, actions: Actions) {
        self.models = models
        self.shortcuts = shortcuts
        self.actions = actions
        model = SettingsModel(pane: SettingsPane(rawValue: settings.lastSettingsPane) ?? .general, updates: updates)
        window = SettingsWindowController(model: model, settings: settings, skills: skills)
        window.onClose = actions.closed
        model.actions = SettingsActions(
            showLogs: { NSWorkspace.shared.open(Log.url.deletingLastPathComponent()) },
            setLaunchAtLogin: { [weak self] on in
                defer { self?.model.launchAtLogin = LoginItem.isOn }
                return LoginItem.set(on)
            },
            applyShortcut: { [weak self] in
                defer { self?.refresh() }
                return shortcuts.apply($0)
            },
            recordingChanged: { [weak self] in
                shortcuts.recording($0)
                self?.refresh()
            },
            saveKey: { [weak self] key, p in self?.saveKey(key, for: p) },
            removeKey: { [weak self] p in self?.removeKey(p) },
            testCloud: { [weak self] p in self?.test(p) },
            refreshBalance: { models.refreshBalance() },
            openAppleSettings: { AppleIntelligence.openSettings() },
            showWelcome: actions.showWelcome,
            showChangelog: actions.showChangelog,
            showUpdate: actions.showUpdate)
        refresh()
    }

    var isVisible: Bool { window.isVisible }

    /// Opens Settings on `pane` (or the last one). A review in progress ends first: its underlines and
    /// popups float above other windows and would cover Settings.
    func show(pane: SettingsPane? = nil) {
        actions.clearScreen()
        shortcuts.retryTaken()
        refresh()
        model.launchAtLogin = LoginItem.isOn
        window.show(pane: pane)
    }

    /// The models' state, as the panes show it.
    func refresh() {
        if model.appleModel != models.apple { model.appleModel = models.apple }
        if model.takenShortcuts != shortcuts.taken { model.takenShortcuts = shortcuts.taken }
        if model.balance != models.balance { model.balance = models.balance }
        if model.savedKeys != models.savedKeys {
            // A test result belongs to the key it ran with.
            for p in model.savedKeys.symmetricDifference(models.savedKeys) {
                cancelTest(for: p)
                model.cloudTest[p] = nil
            }
            model.savedKeys = models.savedKeys
        }
    }

    private func saveKey(_ key: String, for p: CloudProvider) -> String? {
        if let error = models.saveKey(key, for: p) { return error }
        cancelTest(for: p)
        model.cloudTest[p] = nil
        model.showToast(.success, String(localized: "\(p.name) key saved in your Keychain"))
        return nil
    }

    private func removeKey(_ p: CloudProvider) {
        cancelTest(for: p)
        model.cloudTest[p] = nil
        actions.willRemoveKey()
        models.removeKey(p)
        model.showToast(.info, String(localized: "\(p.name) key removed"))
    }

    private func cancelTest(for p: CloudProvider) {
        testTasks[p]?.cancel()
        testTasks[p] = nil
        testTokens[p] = nil
    }

    private func test(_ p: CloudProvider) {
        cancelTest(for: p)
        let token = UUID()
        testTokens[p] = token
        model.cloudTest[p] = .running
        testTasks[p] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.models.test(p)
            guard !Task.isCancelled, self.testTokens[p] == token, self.model.cloudTest[p] == .running else { return }
            self.testTasks[p] = nil
            self.testTokens[p] = nil
            self.model.cloudTest[p] = result
        }
    }
}
