import AppKit
import ApplicationServices

/// What kind of field an element is, and why one gave no text.
extension AX {
    /// An editable WebKit web area (Mail compose): an `AXWebArea` whose value is settable. A web page that
    /// isn't editable reports a value that isn't.
    static func isEditableWebArea(_ el: AXUIElement) -> Bool {
        string(el, kAXRoleAttribute) == "AXWebArea" && isValueSettable(el)
    }

    /// A multi-line text area the user can type in (the checking-as-you-type target), an editable web area
    /// (Mail compose), or a prose field that reports as single-line (`isProseTextField`). Other single-line
    /// fields (URL bars, search boxes, forms) and read-only text (terminal output) are left to the hotkey.
    static func isEditableTextArea(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute)
        guard role == (kAXTextAreaRole as String) || role == "AXWebArea" || isProseTextField(el) else { return false }
        return isValueSettable(el)
    }

    /// An `AXTextField` that holds prose in an app listed in `AppQuirks`: checked as you type like a text area.
    static func isProseTextField(_ el: AXUIElement) -> Bool {
        guard string(el, kAXRoleAttribute) == (kAXTextFieldRole as String),
              (string(el, kAXSubroleAttribute) ?? "").isEmpty else { return false }
        var pid: pid_t = 0
        return AXUIElementGetPid(el, &pid) == .success && AppQuirks.isProseField(el, pid: pid)
    }

    private static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]

    /// Monaco's hidden input area (VS Code and its forks, vscode.dev): the element that holds the editor's text,
    /// `native-edit-context` since VS Code's EditContext input, `inputarea` before it.
    static func isMonacoInput(_ el: AXUIElement) -> Bool {
        guard string(el, kAXRoleAttribute) == kAXTextAreaRole as String else { return false }
        let classes = domClasses(el)
        return classes.contains("native-edit-context") || classes.contains("inputarea")
    }

    /// Why a focused element gave no text. A text role: the field hides its text (`noText`). The window or the app
    /// itself, with no text element anywhere in the window: the app draws its own text and shares nothing
    /// (`appHidesText`; Sublime Text reports its window as focused, probed 2026-11-16). Anything else (a button, a list,
    /// a window that does hold text fields): no text field is focused.
    static func missingTextError(_ el: AXUIElement) -> AXError2 {
        let role = string(el, kAXRoleAttribute) ?? ""
        if textRoles.contains(role) || isEditableWebArea(el) { return .noText }
        guard role == kAXWindowRole as String || role == kAXApplicationRole as String else { return .noFocusedField }
        return containsTextElement(el) ? .noFocusedField : .appHidesText
    }

    /// True when a text field or a web area sits under `el` (breadth-first, at most `budget` elements looked at).
    private static func containsTextElement(_ el: AXUIElement, budget: Int = 400) -> Bool {
        var queue = (copy(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        var seen = 0
        while !queue.isEmpty, seen < budget {
            let child = queue.removeFirst()
            seen += 1
            let role = string(child, kAXRoleAttribute) ?? ""
            if textRoles.contains(role) || role == "AXWebArea" { return true }
            queue += (copy(child, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        // Out of budget: a big tree is a real UI with content, not a self-drawn editor.
        return seen >= budget
    }

    /// Electron apps, Chromium browsers and Gecko apps keep their accessibility tree off until asked (PLAN.md §5).
    /// Gecko doesn't know `AXManualAccessibility` (-25205): a freshly launched Firefox shows only its window
    /// (focused role `AXWindow`, so every check failed with `appHidesText`) until `AXEnhancedUserInterface` is set;
    /// the set reports -25208 but builds the tree (probed 2026-11-22, telegra.ph).
    static func prepare(app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let id = app.bundleIdentifier, AppQuirks.needsEnhancedUserInterface(id) {
            AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}
