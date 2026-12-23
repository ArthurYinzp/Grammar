import AppKit
import GrammarCore
import SwiftUI

/// What the Settings panes call back into (`SettingsController`).
struct SettingsActions {
    var showLogs: () -> Void = {}
    /// Turns launch at login on or off; returns an error message when the system refused.
    var setLaunchAtLogin: (Bool) -> String? = { _ in nil }
    /// Tries a recorded shortcut; returns an error message when it can't be used.
    var applyShortcut: (Shortcut) -> String? = { _ in nil }
    /// Recording a shortcut started (true) or ended (false): the current hotkey is off while recording.
    var recordingChanged: (Bool) -> Void = { _ in }
    /// Saves a pasted API key in the Keychain; returns an error message, or nil.
    var saveKey: (String, CloudProvider) -> String? = { _, _ in nil }
    var removeKey: (CloudProvider) -> Void = { _ in }
    /// Sends one sample sentence to the provider's selected model and reports the result in `cloudTest`.
    var testCloud: (CloudProvider) -> Void = { _ in }
    /// Fetches the DeepSeek balance again (`SettingsModel.balance`).
    var refreshBalance: () -> Void = {}
    /// System Settings › Apple Intelligence & Siri.
    var openAppleSettings: () -> Void = {}
    /// Opens the onboarding window.
    var showWelcome: () -> Void = {}
    /// Opens the full changelog window.
    var showChangelog: () -> Void = {}
    /// Opens the update window (Check Now, or the version already found).
    var showUpdate: () -> Void = {}
}

/// Window state shared by the panes; settings themselves live in `AppSettings`.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var pane: SettingsPane
    @Published var search = ""
    @Published var recording = false
    /// What the recorder sets while `recording`: a popup key, or nil for the global hotkey.
    @Published var recordingTarget: PopupAction?
    @Published var toast: WindowToast?
    @Published var launchAtLogin = false
    /// Providers with a key in the Keychain (`APIKeyStore`); the keys themselves never reach the UI.
    @Published var savedKeys: Set<CloudProvider> = []
    @Published var cloudTest: [CloudProvider: CloudTestState] = [:]
    /// Apple's built-in model on this Mac (Settings › Models' built-in row).
    @Published var appleModel: AppleModelAvailability = .osTooOld
    /// The features whose shortcut another app holds (`ShortcutController.taken`).
    @Published var takenShortcuts: Set<Feature> = []
    var actions = SettingsActions()
    /// The DeepSeek balance (Settings › Models, `ModelController.refreshBalance`).
    @Published var balance: BalanceState = .unknown

    private let toastTimer = WindowToastTimer(duration: 2.4)

    /// For the update rows (General, Privacy, About).
    let updates: UpdateController

    init(pane: SettingsPane, updates: UpdateController) {
        self.pane = pane
        self.updates = updates
    }

    func showToast(_ kind: MessageKind, _ title: String) {
        toastTimer.show(kind, title) { [weak self] in self?.toast = $0 }
    }
}
