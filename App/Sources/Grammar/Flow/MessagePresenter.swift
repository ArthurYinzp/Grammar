import AppKit
import GrammarCore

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
        guard settings.effectivePopupStyle == .island else { return }
        island.showChecking(model: model, local: local, field: field)
    }

    func toast(_ kind: MessageKind, _ title: String, detail: String? = nil, symbol: String? = nil,
               actionTitle: String? = nil, action: (() -> Void)? = nil,
               near frame: CGRect?, duration: TimeInterval = 4) {
        // Island style shows messages in the island (§5.8).
        if settings.effectivePopupStyle == .island {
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
        toast(.warning, String(localized: "Grammar needs Accessibility access to read this field."),
              actionTitle: String(localized: "Open System Settings"), action: { [weak self] in self?.onGrantAccess?() },
              near: nil, duration: 8)
    }

    /// Apple's model can't answer and neither Ollama nor a DeepSeek key is ready.
    func showModelNotReady(_ a: AppleModelAvailability) {
        toast(.info, AppleIntelligence.notReadyTitle(a),
              detail: a == .notEnabled ? String(localized: "Turn it on in System Settings, or configure Ollama or DeepSeek in Settings › Models")
                                       : String(localized: "Configure Ollama or add a DeepSeek key in Settings › Models"),
              actionTitle: a == .notEnabled ? String(localized: "Open System Settings") : String(localized: "Open Models"),
              action: { [weak self] in
                  if a == .notEnabled { AppleIntelligence.openSettings() } else { self?.onOpenSettings?(.models) }
              },
              near: nil, duration: 8)
    }

    /// Why the focused field can't be read.
    func showSnapshotError(_ error: Error, appName: String?) {
        switch error as? AXError2 {
        case .notTrusted:
            showAccessibilityMissing()
        case .secureField:
            toast(.warning, String(localized: "Grammar doesn't read password fields."), near: nil)
        case .secureInput:
            toast(.warning, String(localized: "Grammar doesn't read password fields."), detail: String(localized: "Secure input is on"), near: nil)
        case .noFocusedField:
            toast(.info, String(localized: "No text field is focused."), detail: String(localized: "Click into a text field and try again"), near: nil)
        case .noText:
            toast(.info, String(localized: "This field doesn't share its text with macOS."), detail: String(localized: "Grammar can't check it here"),
                  near: nil)
        case .brailleSupportOff:
            toast(.info, String(localized: "Turn on braille support in Google Docs."),
                  detail: String(localized: "Tools → Accessibility: screen reader and braille support. Docs then shares its text"),
                  near: nil, duration: 8)
        case .editorHidesText:
            toast(.info, String(localized: "Turn on screen reader support in \(appName ?? String(localized: "this editor"))."),
                  detail: String(localized: "Settings: editor.accessibilitySupport → on. The editor then shares its text"),
                  near: nil, duration: 8)
        case .appHidesText:
            // Sublime Text, Zed, canvas apps: they draw their own text, so there's nothing to read.
            toast(.info, String(localized: "\(appName ?? String(localized: "This app")) doesn't share its text with macOS."),
                  detail: String(localized: "Grammar can't check it here"), near: nil, duration: 6)
        default:
            toast(.error, error.localizedDescription, near: nil)
        }
    }
}
