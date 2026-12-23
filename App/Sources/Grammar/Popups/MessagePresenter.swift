import AppKit
import GrammarCore

/// What a hotkey check says when it opens no review.
struct CheckMessage: Equatable {
    var kind: MessageKind
    var title: String

    static var noMistakes: String { String(localized: "No mistakes") }

    /// The message for a check without fixes. It never claims "No mistakes" for text that wasn't checked.
    static func withoutFixes(_ r: CheckPipeline.Result) -> CheckMessage {
        if r.rejectedChunks + r.skippedChunks + r.deferredChunks > 0 {
            return CheckMessage(kind: .warning, title: String(localized: "Part of the text couldn't be checked"))
        }
        if r.totalChunks == r.foreignChunks + r.protectedChunks {
            return CheckMessage(kind: .info, title: r.foreignChunks > 0 ? String(localized: "Only English is checked")
                                                                        : String(localized: "Nothing to check"))
        }
        return CheckMessage(kind: .success, title: noMistakes)
    }
}

/// Short messages to the user (§5.7, §5.8): glass toasts, or the island in island style. Owns the toast panel and
/// the island; the review shows its fixes on the same island.
@MainActor
final class MessagePresenter {
    let island = IslandPanel()
    /// The message's button, or the check itself, needs one of these.
    var onGrantAccess: (() -> Void)?
    /// A message said that Accessibility access is missing: follow the permission.
    var onAccessMissing: (() -> Void)?
    var onOpenSettings: ((SettingsPane) -> Void)?

    private let settings: AppSettings
    private let toasts = ToastPanel()

    init(settings: AppSettings) {
        self.settings = settings
    }

    var isVisible: Bool { toasts.isVisible || island.isVisible }

    /// Takes every message off the screen at once (a check starts, a window opens).
    func clear() {
        toasts.hide(animated: false)
        island.hide(animated: false)
    }

    func hideToasts() { toasts.hide(animated: false) }

    /// Island style: the island shows that a check runs.
    func showChecking(model: String, local: Bool = true, field: CGRect?) {
        guard settings.popupStyle == .island else { return }
        island.showChecking(model: model, local: local, field: field)
    }

    func toast(_ kind: MessageKind, _ title: String, detail: String? = nil, symbol: String? = nil,
               actionTitle: String? = nil, action: (() -> Void)? = nil,
               near frame: CGRect?, duration: TimeInterval = 4) {
        // Island style shows messages in the island (§5.8), unless a fix under review is on it.
        if settings.popupStyle == .island, !island.isShowingReview {
            toasts.hide(animated: false)
            island.showMessage(kind: kind, title: title, detail: detail, symbol: symbol, actionTitle: actionTitle,
                               action: action, field: frame, duration: duration)
            return
        }
        toasts.show(ToastContent(kind: kind, title: title, detail: detail, symbol: symbol,
                                 actionTitle: actionTitle, action: action, duration: duration),
                    field: frame)
    }

    func showAccessibilityMissing() {
        onAccessMissing?()
        // Longer than 4 s: the user needs time to reach the button.
        toast(.warning, String(localized: "Accessibility access is off"),
              actionTitle: String(localized: "Open System Settings"), action: { [weak self] in self?.onGrantAccess?() },
              near: nil, duration: 8)
    }

    /// Apple's model can't answer and no DeepSeek key is ready.
    func showModelNotReady(_ a: AppleModelAvailability) {
        toast(.info, AppleIntelligence.notReadyTitle(a),
              actionTitle: a == .notEnabled ? String(localized: "Open System Settings") : String(localized: "Open Models"),
              action: { [weak self] in
                  if a == .notEnabled { AppleIntelligence.openSettings() } else { self?.onOpenSettings?(.models) }
              },
              near: nil, duration: 8)
    }

    /// A message whose button opens the settings pane that changes it.
    func toast(_ kind: MessageKind, _ title: String, opens pane: SettingsPane, near frame: CGRect? = nil,
               duration: TimeInterval = 6) {
        toast(kind, title, symbol: kind == .warning ? "exclamationmark.triangle" : nil,
              actionTitle: String(localized: "Open \(pane.title)"), action: { [weak self] in self?.onOpenSettings?(pane) },
              near: frame, duration: duration)
    }

    /// Why the focused field can't be read.
    func showSnapshotError(_ error: Error, appName: String?) {
        switch error as? AXError2 {
        case .notTrusted:
            showAccessibilityMissing()
        case .secureField:
            toast(.warning, String(localized: "Password fields are never read"), near: nil)
        case .secureInput:
            toast(.warning, String(localized: "Password fields are never read"), detail: String(localized: "Secure input is on"), near: nil)
        case .noFocusedField:
            toast(.info, String(localized: "No text field is focused"), near: nil)
        case .noText:
            toast(.info, String(localized: "This field doesn't share its text"), near: nil)
        case .brailleSupportOff:
            toast(.info, String(localized: "Turn on braille support in Google Docs"),
                  detail: String(localized: "Tools › Accessibility"),
                  near: nil, duration: 8)
        case .editorHidesText:
            toast(.info, String(localized: "Turn on screen reader support in \(appName ?? String(localized: "this editor"))"),
                  detail: String(localized: "editor.accessibilitySupport: on"),
                  near: nil, duration: 8)
        case .appHidesText:
            // Sublime Text, Zed, canvas apps: they draw their own text, so there's nothing to read.
            toast(.info, String(localized: "\(appName ?? String(localized: "This app")) doesn't share its text"), near: nil, duration: 6)
        default:
            toast(.error, error.localizedDescription, near: nil)
        }
    }
}
