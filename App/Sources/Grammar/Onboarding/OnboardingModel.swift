import AppKit
import GrammarCore
import SwiftUI

/// Onboarding pages (PLAN.md §7 Phase 1 "Onboarding window"), in order. The model comes before Accessibility:
/// a download can run while the permission is given, and the Accessibility page can't be skipped.
enum OnboardingStep: Int, CaseIterable {
    case welcome, model, access, tryIt, popup, done
}

/// Where checks stand, for the model and "Try it" pages (set by `OnboardingController.refresh`).
enum OnboardingEngine: Equatable {
    /// Apple's built-in model answers, or DeepSeek checks alone with a saved key.
    case ready(model: String, cloud: Bool)
    /// Nothing can check: why (Apple Intelligence off or missing, and no DeepSeek key).
    case unavailable(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// The result of the sample check on the "Try it" page.
enum OnboardingTryState: Equatable {
    case idle
    case checking
    case done(text: String, edits: [Edit], seconds: Double)
    case failed(String)
}

/// What the onboarding pages call back into (`OnboardingController`).
struct OnboardingActions {
    /// Adds Grammar to System Settings › Privacy & Security › Accessibility (the system prompt) and opens it.
    var openAccessibility: () -> Void = {}
    /// Shows Grammar.app in Finder, for the "+" button of the Accessibility list.
    var revealApp: () -> Void = {}
    /// System Settings › Apple Intelligence & Siri.
    var openAppleSettings: () -> Void = {}
    /// Saves the DeepSeek key; returns an error message when the Keychain refused.
    var saveKey: (String) -> String? = { _ in nil }
    var openSettings: (SettingsPane) -> Void = { _ in }
    /// Checks a sample text with the current model (no field, no Accessibility). Edits are relative to the text.
    var tryCheck: (String) async throws -> [Edit] = { _ in [] }
    /// Opens a practice note in TextEdit, to try the shortcut in a real app.
    var openPractice: () -> Void = {}
    /// Returns an error message when the system refused.
    var setLaunchAtLogin: (Bool) -> String? = { _ in nil }
    /// The last page's Finish: onboarding is done.
    var finish: () -> Void = {}
}

/// Window state; settings live in `AppSettings`.
@MainActor
final class OnboardingModel: ObservableObject {
    @Published var step: OnboardingStep = .welcome
    @Published var trusted = false
    /// The user pressed Open System Settings at least once (the page then says what to do there).
    @Published var askedForAccess = false
    /// A DeepSeek key is saved.
    @Published var hasKey = false
    /// Apple's built-in model on this Mac.
    @Published var appleModel: AppleModelAvailability = .osTooOld
    @Published var engine: OnboardingEngine = .unavailable("")
    @Published var tryState: OnboardingTryState = .idle
    @Published var launchAtLogin = false
    @Published var message: WindowToast?
    var actions = OnboardingActions()

    private let messageTimer = WindowToastTimer(duration: 3)

    /// For the update row on the last page.
    let updates: UpdateController

    init(updates: UpdateController) { self.updates = updates }

    func go(_ step: OnboardingStep) {
        withAnimation(DS.Motion.reduceMotion ? nil : .snappy(duration: 0.28)) { self.step = step }
    }

    func next() {
        if let n = OnboardingStep(rawValue: step.rawValue + 1) { go(n) } else { actions.finish() }
    }

    func back() {
        if let p = OnboardingStep(rawValue: step.rawValue - 1) { go(p) }
    }

    func showMessage(_ kind: MessageKind, _ title: String) {
        messageTimer.show(kind, title) { [weak self] in self?.message = $0 }
    }
}
