import Foundation

enum AXError2: Error, LocalizedError {
    /// `appHidesText`: the app draws its own text (Sublime Text, Zed, canvas apps) and its window has no text element
    /// at all, so nothing can be read. `noText`: a text field is focused but gives no text.
    case notTrusted, noFocusedField, secureField, secureInput, noText, appHidesText, textChanged, writeFailed
    /// A canvas editor that shares its text only with braille support on (Google Docs, `MirrorSurface`).
    case brailleSupportOff
    /// A Monaco code editor (VS Code, Cursor, VSCodium, vscode.dev) that shares its text only with screen reader
    /// support on (`editor.accessibilitySupport`): its input area reads empty (probed 2026-11-22, VS Code 1.106).
    case editorHidesText

    var errorDescription: String? {
        switch self {
        case .notTrusted: String(localized: "Grammar needs Accessibility permission (System Settings → Privacy & Security → Accessibility).")
        case .noFocusedField: String(localized: "No text field is focused. Click into a text field and try again.")
        case .secureField: String(localized: "Password fields are never read.")
        case .secureInput: String(localized: "Secure input is on (a password field, or an app such as Terminal with Secure Keyboard Entry). Grammar doesn't read text while it's on.")
        case .noText: String(localized: "This field doesn't share its text with macOS.")
        case .appHidesText: String(localized: "This app doesn't share its text with macOS, so Grammar can't check it here.")
        case .textChanged: String(localized: "The text changed since it was checked. Run the check again.")
        case .writeFailed: String(localized: "This app didn't accept the change, so nothing was replaced. Details: menu → Show Grammar Log.")
        case .brailleSupportOff: String(localized: "Google Docs shares its text only with braille support on: in Docs, choose Tools → Accessibility and turn on screen reader and braille support.")
        case .editorHidesText: String(localized: "This editor shares its text only with screen reader support on: set editor.accessibilitySupport to on in its settings.")
        }
    }
}
