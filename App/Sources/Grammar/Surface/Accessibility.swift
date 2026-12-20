import AppKit
import ApplicationServices
import Carbon
import GrammarCore

/// Snapshot of the focused text field.
struct FieldSnapshot {
    /// The text the check reads and writes: the focused field, or the document it is part of (`SurfaceResolver`).
    let surface: TextSurface
    /// The focused element (the surface's anchor).
    var element: AXUIElement { surface.anchor }
    let pid: pid_t
    let text: String
    let selection: NSRange?
    /// Screen frame in Cocoa coordinates (bottom-left origin), if the app reports one.
    let frame: CGRect?
}

/// How `AX.replace` reads and selects a field whose text isn't the element's own value (a surface that reads
/// through text markers, `MarkerEditorSurface`). Without one, `AX.replace` uses `AX.text` / `AX.select` on the element.
struct FieldAccess {
    let read: () -> String?
    /// Selects the range of the text as just read and proves it, like `AX.select`.
    let select: (NSRange, String) -> Bool
}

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

enum AX {
    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Attributes

    static func copy(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        copy(el, attr) as? String
    }

    /// `AXSelectedTextRange` in value offsets (a Safari 27 field that counts one break per paragraph is converted,
    /// `WebKitParagraphBreaks`).
    static func selectedRange(_ el: AXUIElement) -> NSRange? {
        guard let v = copy(el, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r) else { return nil }
        let range = NSRange(location: r.location, length: r.length)
        if let shared = SharedTextFields.offset(for: el) { return shared.field(range) }
        return WebKitParagraphBreaks.map(for: el)?.valueRange(range) ?? range
    }

    /// Sets `AXSelectedTextRange` to `range` as given. A Safari 27 field that reads its selection in one break per
    /// paragraph may still take it in value offsets: `AX.select` tries both and proves which (`WebKitParagraphBreaks`).
    @discardableResult
    static func setSelectedRange(_ el: AXUIElement, _ range: NSRange) -> Bool {
        let range = SharedTextFields.offset(for: el)?.shared(range) ?? range
        var cf = CFRange(location: range.location, length: range.length)
        guard let v = AXValueCreate(.cfRange, &cf) else { return false }
        return AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) == .success
    }

    static func setSelectedText(_ el: AXUIElement, _ text: String) -> Bool {
        AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    /// Element frame converted from AX (top-left origin of the primary screen) to Cocoa coordinates.
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard var r = axFrame(el) else { return nil }
        if let shift = VCLGeometry.elementShift(el) { r.origin.y += shift }
        return cocoa(r)
    }

    /// Element frame as AX reports it (top-left origin, y down), with no app quirk applied.
    static func axFrame(_ el: AXUIElement) -> CGRect? {
        guard let p = copy(el, kAXPositionAttribute), let s = copy(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// AX global coordinates (top-left origin of the primary screen, y down) → Cocoa (bottom-left, y up).
    static func cocoa(_ r: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: r.minX, y: primary.frame.maxY - r.minY - r.height, width: r.width, height: r.height)
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = copy(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// The window that holds `el`.
    static func window(of el: AXUIElement) -> AXUIElement? {
        element(el, kAXWindowAttribute)
    }

    /// The nearest scroll area around `el` (a few levels up), or nil.
    static func scrollArea(around el: AXUIElement) -> AXUIElement? {
        var cur = el
        for _ in 0..<8 {
            guard let parent = element(cur, kAXParentAttribute) else { return nil }
            if string(parent, kAXRoleAttribute) == (kAXScrollAreaRole as String) { return parent }
            cur = parent
        }
        return nil
    }

    // MARK: Text bounds (underlines)

    /// One screen rect per line for `range` of `text` (the field's current value). A range that wraps comes
    /// back from AX as one tall rect, so it is split by asking for each character and grouping by line.
    /// Nil when AX gives no bounds.
    static func lineRects(_ el: AXUIElement, range: NSRange, in text: String) -> [CGRect]? {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, let whole = bounds(el, range, text: text) else { return nil }
        let first = ns.rangeOfComposedCharacterSequence(at: range.location)
        guard let f = bounds(el, first, text: text), whole.height > f.height * 1.5 else { return [whole] }
        var lines: [CGRect] = []
        var i = range.location
        while i < NSMaxRange(range) {
            let c = ns.rangeOfComposedCharacterSequence(at: i)
            i = NSMaxRange(c)
            // Spaces at a line end can report odd rects; the words around them are enough.
            if ns.substring(with: c).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let r = bounds(el, c, text: text) else { continue }
            if let last = lines.last, abs(last.midY - r.midY) < min(last.height, r.height) / 2 {
                lines[lines.count - 1] = last.union(r)
            } else {
                lines.append(r)
            }
        }
        return lines.isEmpty ? [whole] : lines
    }

    /// The part of `el` the user can see: its frame clipped to its scroll area and window. Nil if unknown.
    static func visibleFrame(_ el: AXUIElement) -> CGRect? {
        var clip = frame(el)
        // A field frame that lies wholly outside its own window is wrong (an app that flips y with the wrong
        // screen height): clip to the window, which apps report correctly, so bounds can still be checked.
        if let own = clip, let w = window(of: el).flatMap(frame), !own.intersects(w) { clip = w }
        for other in [scrollArea(around: el), window(of: el)].compactMap({ $0 }) {
            guard let f = frame(other) else { continue }
            clip = clip.map { $0.intersection(f) } ?? f
        }
        guard let clip, !clip.isNull, clip.width > 1, clip.height > 1 else { return nil }
        return clip
    }

    /// The characters the field shows (`AXVisibleCharacterRange`; for an editable web area, which has none, the
    /// text markers at the corners of its visible frame; for a Chromium rich editor, which reports the whole
    /// field or 0+0, its text leaves on screen). Nil when unknown.
    static func visibleCharacterRange(_ el: AXUIElement) -> NSRange? {
        var reported: NSRange?
        if let v = copy(el, kAXVisibleCharacterRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(v as! AXValue, .cfRange, &r), r.length > 0 {
                let range = NSRange(location: r.location, length: r.length)
                if let shared = SharedTextFields.offset(for: el) {
                    reported = shared.field(range)
                } else {
                    reported = WebKitParagraphBreaks.map(for: el)?.valueRange(range) ?? range
                }
            }
        }
        if isEditableWebArea(el) { return reported ?? visibleMarkerRange(el) }
        // Chromium `contenteditable` says the whole field is visible (or 0+0 before it has focus), and gives no
        // bounds on the field itself: its leaves tell what's on screen. Only worth it for a long field.
        if reported.map({ $0.location == 0 }) ?? true, let text = text(el), (text as NSString).length > 1500,
           reported.map({ $0.length >= (text as NSString).length }) ?? true,
           nativeBounds(el, NSRange(location: 0, length: 1)) == nil {
            var why: [String] = []
            // Failed frames and the search's end, not the frames that were fine.
            if let onScreen = leafVisibleRange(el, text: text, trace: { if !$0.contains(": {{") { why.append($0) } }) {
                return onScreen
            }
            // Once per field: the check then covers the whole field (slow on a long page), so say why.
            if fallbackLogged.map({ !CFEqual($0, el) }) ?? true {
                fallbackLogged = el
                Log.write("visible range: whole field (\((text as NSString).length) UTF-16); leaves gave none: \(why.suffix(4).joined(separator: "; "))")
            }
        }
        return reported
    }

    /// The last field whose visible range fell back to the whole field (logged once).
    nonisolated(unsafe) private static var fallbackLogged: AXUIElement?

    /// A multi-line text area the user can type in (the checking-as-you-type target), an editable web area
    /// (Mail compose), or a prose field that reports as single-line (`isProseTextField`). Other single-line
    /// fields (URL bars, search boxes, forms) and read-only text (terminal output) are left to the hotkey.
    static func isEditableTextArea(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute)
        guard role == (kAXTextAreaRole as String) || role == "AXWebArea" || isProseTextField(el) else { return false }
        return isValueSettable(el)
    }

    private static func isValueSettable(_ el: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    /// Apps whose prose fields report as single-line `AXTextField`s, with the `AXIdentifier`s that qualify (nil:
    /// any plain text field with no description). Messages: the Catalyst composer, which grows to several lines
    /// (its search box is an `AXSearchField`). Reminders: the title and notes of each reminder (the sidebar's
    /// list names are text fields too, but carry the list name as their description). 2026-11-20.
    private static let proseTextFields: [String: Set<String>?] = [
        "com.apple.MobileSMS": ["messageBodyField"],
        "com.apple.reminders": nil,
    ]

    /// An `AXTextField` that holds prose in an app listed in `proseTextFields`: checked as you type like a text area.
    static func isProseTextField(_ el: AXUIElement) -> Bool {
        guard string(el, kAXRoleAttribute) == (kAXTextFieldRole as String),
              (string(el, kAXSubroleAttribute) ?? "").isEmpty else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success,
              let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              let rule = proseTextFields[id] else { return false }
        if let ids = rule { return string(el, kAXIdentifierAttribute).map(ids.contains) ?? false }
        return (string(el, kAXDescriptionAttribute) ?? "").isEmpty
    }

    /// The app gives real text bounds for `text` in `el`: two different characters get two different, non-empty
    /// rects (some web and Electron fields answer every range with the field's or the caret's rect).
    /// `visible` (the field's visible characters, when known) keeps the probe on screen.
    static func hasTextBounds(_ el: AXUIElement, text: String, visible: NSRange? = nil) -> Bool {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var search = visible.map { NSIntersectionRange($0, all) } ?? all
        if ns.rangeOfCharacter(from: .letters, range: search).location == NSNotFound { search = all }
        let f = ns.rangeOfCharacter(from: .letters, range: search)
        guard f.location != NSNotFound else { return false }
        let first = ns.rangeOfComposedCharacterSequence(at: f.location)
        let last = ns.rangeOfComposedCharacterSequence(
            at: ns.rangeOfCharacter(from: .letters, options: .backwards, range: search).location)
        guard let a = bounds(el, first, text: text) else { return false }
        guard last != first else { return true }
        guard let b = bounds(el, last, text: text) else { return false }
        return a != b
    }

    static func isSecureField(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute) ?? ""
        let subrole = string(el, kAXSubroleAttribute) ?? ""
        return subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField"
    }

    // MARK: App quirks

    private static let chromiumBundlePrefixes = [
        "com.google.Chrome", "org.chromium", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser", "com.vivaldi", "com.operasoftware",
    ]

    /// Gecko apps (Firefox and its forks, Thunderbird).
    private static let geckoBundlePrefixes = [
        "org.mozilla.", "app.zen-browser.", "io.gitlab.librewolf-community", "net.waterfox.", "one.ablaze.floorp",
    ]

    /// Gecko's `AXSelectedText` setter ignores the selection it reports: in a `contenteditable` it replaced the
    /// whole field with the replacement, in a `<textarea>` it wrote at another offset (Firefox, 2026-11-20), while
    /// `AXSelectedTextRange` and `AXSelectedText` read back the range asked for, so `select`'s proof can't catch
    /// it. These apps are written by select + paste only.
    static func neverWritesByAccessibility(pid: pid_t) -> Bool { isGecko(pid: pid) }

    /// The app is built on Gecko (Firefox and its forks, Thunderbird).
    static func isGecko(pid: pid_t) -> Bool {
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return geckoBundlePrefixes.contains(where: { id.hasPrefix($0) })
    }

    /// Electron apps, Chromium browsers and Gecko apps keep their accessibility tree off until asked (PLAN.md §5).
    /// Gecko doesn't know `AXManualAccessibility` (-25205): a freshly launched Firefox shows only its window
    /// (focused role `AXWindow`, so every check failed with `appHidesText`) until `AXEnhancedUserInterface` is set;
    /// the set reports -25208 but builds the tree (probed 2026-11-22, telegra.ph).
    static func prepare(app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let id = app.bundleIdentifier,
           (chromiumBundlePrefixes + geckoBundlePrefixes).contains(where: { id.hasPrefix($0) }) {
            AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    // MARK: Read

    static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        if let v = copy(app, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        let sys = AXUIElementCreateSystemWide()
        if let v = copy(sys, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        return nil
    }

    /// Some app has secure input on (a password field has the keyboard): nothing may be read or written.
    static var secureInputIsOn: Bool { IsSecureEventInputEnabled() }

    static func snapshot(pid: pid_t) throws -> FieldSnapshot {
        guard isTrusted(prompt: false) else { throw AXError2.notTrusted }
        // Secure input is system-wide: some app (often a password field or a terminal's
        // "Secure Keyboard Entry") has it on. Don't read anything while it's on.
        if IsSecureEventInputEnabled() { throw AXError2.secureInput }
        guard var el = focusedElement(pid: pid) else { throw AXError2.noFocusedField }
        if isSecureField(el) { throw AXError2.secureField }
        // The focused field may be one paragraph of a bigger document: the surface decides what the text is.
        var surface = SurfaceResolver.surface(for: el, pid: pid)
        // A woken canvas (`DormantCanvasStrategy`) resolved the element focused after waking: look at that one.
        if CanvasWake.isDormant(el), !CFEqual(surface.anchor, el) {
            el = surface.anchor
            if isSecureField(el) { throw AXError2.secureField }
        }
        if surface.isSecure { throw AXError2.secureField }
        var text = surface.text()
        if text == nil, missingTextError(el) == .appHidesText {
            // Chromium and Electron build their tree only after `prepare`: the first read can see a bare window.
            Thread.sleep(forTimeInterval: 0.3)
            if let again = focusedElement(pid: pid) {
                el = again
                if isSecureField(el) { throw AXError2.secureField }
                surface = SurfaceResolver.surface(for: el, pid: pid)
                if surface.isSecure { throw AXError2.secureField }
                text = surface.text()
            }
        }
        if let t = text, t.allSatisfy(\.isWhitespace), isMonacoInput(el) {
            // With `editor.accessibilitySupport` on "auto" the editor turns screen reader mode on a moment after
            // `prepare` and only then fills its input area; "off" keeps it empty for good.
            Thread.sleep(forTimeInterval: 0.5)
            text = surface.text()
            if let t = text, t.allSatisfy(\.isWhitespace) {
                Log.write("snapshot: code editor input is empty → \(AXError2.editorHidesText)")
                throw AXError2.editorHidesText
            }
        }
        guard let text else {
            let error = surface.unreadableError ?? missingTextError(el)
            Log.write("snapshot: no text, focused role \(string(el, kAXRoleAttribute) ?? "none") → \(error)")
            throw error
        }
        return FieldSnapshot(surface: surface, pid: pid, text: text, selection: surface.selection(),
                             frame: surface.frame())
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

    // MARK: Write

    /// Polls the element's text (`text(el)`) until `done` accepts it or `timeout` passes.
    /// Chromium and Electron update AXValue asynchronously after a write.
    static func waitForValue(_ el: AXUIElement, timeout: TimeInterval, read: (() -> String?)? = nil,
                             until done: (String?) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if done(read.map { $0() } ?? text(el)) { return true }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    static func isFocused(_ el: AXUIElement, pid: pid_t) -> Bool {
        guard let f = focusedElement(pid: pid) else { return false }
        return CFEqual(f, el)
    }

    /// Polls `isFocused` until it holds or `timeout` passes. After our key panel hides, focus goes back to the
    /// target app's window a moment later (Electron reports no focused field while its window isn't key).
    /// A focused element that shows the very same text as `el` (`isTextTwin`) counts as `el`.
    static func waitForFocus(_ el: AXUIElement, pid: pid_t, timeout: TimeInterval, orHolders holders: [AXUIElement] = []) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let f = focusedElement(pid: pid) {
                if CFEqual(f, el) || holders.contains(where: { CFEqual($0, f) }) { return true }
                if isTextTwin(f, of: el) {
                    Log.write("focus: on another field that shows the same text (a page of the same document); counts as the field")
                    return true
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    /// True when `other` is one of the fields `el` says it shares its text with (`AXSharedTextUIElements`) and holds
    /// exactly `el`'s value. Pages (probed 2026-11-30) gives every page of a document its own `Body` text area, each
    /// with the whole text and counting in it; selecting a fix on another page moves the focus to that page's area,
    /// and a paste there lands in the same text at the same selection. Word's pages hold only their own text, so
    /// they never pass.
    static func isTextTwin(_ other: AXUIElement, of el: AXUIElement) -> Bool {
        guard let list = copy(el, "AXSharedTextUIElements") as? [AXUIElement],
              list.contains(where: { CFEqual($0, other) }),
              let mine = string(el, kAXValueAttribute), !mine.isEmpty,
              let theirs = string(other, kAXValueAttribute) else { return false }
        return mine == theirs
    }

    /// What the app reports as focused, for the log: role and owning pid, no text.
    static func focusDescription(pid: pid_t) -> String {
        guard let f = focusedElement(pid: pid) else { return "nothing focused" }
        var owner: pid_t = 0
        AXUIElementGetPid(f, &owner)
        return "\(string(f, kAXRoleAttribute) ?? "?") in pid \(owner)" + (owner == pid ? "" : " (not the target app)")
    }

    /// Why a check found no letters, for the log: the focused element (role, subrole, DOM classes, children), which
    /// surface read it, and lengths and ranges only, never text. Tells a wrong element (an empty helper field) from a
    /// field that reports an empty value, or a selection read in the wrong place.
    static func emptyFieldDescription(_ snap: FieldSnapshot, scope: NSRange) -> String {
        let el = snap.element
        let role = string(el, kAXRoleAttribute) ?? "?"
        let subrole = string(el, kAXSubroleAttribute).map { "/\($0)" } ?? ""
        let classes = domClasses(el).prefix(6).joined(separator: " ")
        let children = (copy(el, kAXChildrenAttribute) as? [AXUIElement])?.count ?? 0
        let rawLength = string(el, kAXValueAttribute).map { String(($0 as NSString).length) } ?? "nil"
        let count = (copy(el, kAXNumberOfCharactersAttribute) as? Int).map(String.init) ?? "nil"
        let selection = snap.selection.map { "\($0.location)+\($0.length)" } ?? "none"
        let scoped = (snap.text as NSString).substring(with: scope)
        let blank = scoped.isEmpty ? ", scope empty" : scoped.allSatisfy(\.isWhitespace) ? ", scope whitespace only" : ", scope has no letters"
        return "focused \(role)\(subrole)" + (classes.isEmpty ? "" : " .\(classes)")
            + ", \(children) child(ren), surface \(type(of: snap.surface))"
            + ", text \((snap.text as NSString).length) chars\(blank), AXValue \(rawLength), AXNumberOfCharacters \(count)"
            + ", selection \(selection), scope \(scope.location)+\(scope.length)"
            + ", focus now: \(focusDescription(pid: snap.pid))"
    }

    /// Replaces `range` (which must still contain `original`) with `replacement` in `el`.
    ///
    /// Success means: the field changed, and everything up to the end of the replacement is what we expect.
    /// Text after the range isn't compared: some apps report it slightly differently after an edit, and
    /// edits are applied from the end, so that text was already handled.
    /// Tries the Accessibility API first. Falls back to select + paste only if the field is still untouched,
    /// the range could be selected, and `el` is still focused, so a keystroke never lands in another field.
    /// Paste uses the clipboard; the caller holds `Clipboard` around the whole apply, which restores it once after.
    /// `beforeKeystroke` runs before the fallback's focus check and keys (e.g. to hide our panel so the keys reach
    /// the field); it runs only when the field is provably untouched.
    /// `pasteOnly` skips the Accessibility write (and its 1 s wait) when an earlier fix in this session already
    /// needed the paste fallback; so does a field of a kind that ignored it before (`PasteOnly`, learned while
    /// Grammar runs). The paste path keeps all of its checks. An editable web area (Mail compose)
    /// always pastes: it has no `AXSelectedText` to set, and its range is selected through text markers.
    /// `focusHolders`: elements whose focus also counts as the field's (a block editor's page-wide root, which the
    /// app reports as focused while its window isn't key, wherever the selection is); the range is selected again
    /// and proven before any key goes out, so the paste can only land where the proven selection is.
    static func replace(in el: AXUIElement, pid: pid_t, range: NSRange, original: String, replacement: String,
                        pasteOnly: Bool = false, beforeKeystroke: () -> Void = {},
                        normalize: @escaping (String) -> String = { $0 },
                        focusHolders: [AXUIElement] = [], access: FieldAccess? = nil,
                        onUntouched: () -> Void = {}) -> Bool {
        // How the field is read and selected: `AX.text` / `AX.select` on `el`, or the surface's own (`access`).
        let readRaw: () -> String? = access?.read ?? { text(el) }
        let selectRange: (NSRange, String) -> Bool = access?.select ?? { select(el, $0, in: $1) }
        let waitForField = { (timeout: TimeInterval, done: (String?) -> Bool) -> Bool in
            waitForValue(el, timeout: timeout, read: readRaw, until: done)
        }
        // What the field holds, as the caller compares it (`normalize`: a surface whose app swaps equivalent
        // characters by itself; the identity for every other field).
        let read = { readRaw().map(normalize) }
        let tag = "edit @\(range.location)+\(range.length) \(Log.pair(original, replacement))"
        lastPasteBlocked = false
        guard let raw = readRaw() else {
            Log.write("\(tag): can't read value")
            return false
        }
        let before = normalize(raw)
        let bns = before as NSString
        guard NSMaxRange(range) <= bns.length, bns.substring(with: range) == original else {
            Log.write("\(tag): field no longer has the original text there: \(Log.snippet(before, around: range))")
            return false
        }
        // Quotes compared folded: apps that curl a pasted quote (Slack: "doesn't" → "doesn’t") wrote the fix all the
        // same. One UTF-16 unit either way, so the prefix still ends where the replacement does.
        let prefix = QuoteFolding.fold(bns.substring(to: range.location) + replacement)
        let applied: (String?) -> Bool = { v in
            guard let v, v != before else { return false }
            return QuoteFolding.fold(v).hasPrefix(prefix)
        }

        var written = false
        var triedAccessibility = false
        // A field of a kind that already ignored the Accessibility write and took the paste (Slack) pastes at once.
        let kind = PasteOnly.kind(of: el, pid: pid)
        let learnedPasteOnly = PasteOnly.contains(kind)
        if !pasteOnly, access == nil, !learnedPasteOnly, !isEditableWebArea(el), !neverWritesByAccessibility(pid: pid) {
            // The selection is proven (its text is `original`) before anything is written: Chrome's offsets can
            // land elsewhere while reading back as the range asked for.
            triedAccessibility = selectRange(range, raw)
            written = triedAccessibility && setSelectedText(el, replacement)
            // The value decides, not the AX result: some apps (Telegram) apply the write and still return an
            // error. `applied` is the same strict check either way; a reported failure just gets a shorter wait.
            // Apply must feel immediate. Most accessibility writes show up on the first read; the short caps here
            // only cover the first write into a field that ignores AX (later writes paste directly). The fallback
            // still runs only when the field still holds exactly its original text, so a write is never duplicated
            // over a changed field.
            if waitForField(written ? 0.15 : 0.08, { applied($0.map(normalize)) }) {
                Log.write("\(tag): ok (accessibility" + (written ? ")" : ", though the app reported an error)"))
                return true
            }
        }

        // Only fall back if the field is provably untouched; otherwise we'd risk a double insert.
        let now = read()
        guard now == before else {
            Log.write("\(tag): write=\(written), value changed unexpectedly: \(Log.snippet(now ?? "<nil>", around: range))")
            return false
        }
        // Our panels go first: while one of them is key, the target app may report no focused field (Electron,
        // e.g. Obsidian), and the keystrokes must reach the field anyway. The focus check itself stays strict.
        beforeKeystroke()
        // Keystrokes go to the frontmost app: it must be the field's (our panels never activate).
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            Log.write("\(tag): write=\(written), field unchanged but its app isn't in front; no paste fallback")
            return false
        }
        guard waitForFocus(el, pid: pid, timeout: 0.5, orHolders: focusHolders) else {
            Log.write("\(tag): write=\(written), field unchanged and no longer focused (\(focusDescription(pid: pid))); no paste fallback")
            onUntouched()
            return false
        }
        guard selectRange(range, raw) else {
            Log.write("\(tag): write=\(written), field unchanged, and can't select the range for the paste fallback")
            onUntouched()
            return false
        }
        let ok: Bool
        if replacement.isEmpty {
            guard range.length > 0 else { return true }
            postKey(51)  // Delete removes the selected range
            ok = waitForField(1.5, { applied($0.map(normalize)) })
        } else {
            // A second paste route runs only after a grace period with the field exactly as before (a slow app may
            // still take the first paste), then with the field focused, in front, and the range selected and proven
            // again. One paste changes the length by exactly this much; a second route must match it.
            let expectedLength = bns.length - range.length + (replacement as NSString).length
            let settle: () -> PasteSettle = {
                guard waitForField(1.0, { $0.map(normalize) != before }) else { return .quiet }
                return applied(read()) ? .landedLate : .changed
            }
            let readyForSecondTry: () -> Bool = {
                guard read() == before else {
                    Log.write("\(tag): the field changed after the first paste; no second try")
                    return false
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    Log.write("\(tag): another app came to the front after the paste (\(frontmostName())); no second try")
                    return false
                }
                guard waitForFocus(el, pid: pid, timeout: 0.3, orHolders: focusHolders), selectRange(range, raw) else {
                    Log.write("\(tag): the field lost its focus or selection after the paste; no second try")
                    return false
                }
                return true
            }
            ok = paste(replacement, pid: pid, tag: tag,
                       landed: { waitForField(1.5, { applied($0.map(normalize)) }) },
                       settle: settle, readyForSecondTry: readyForSecondTry,
                       onePaste: { read().map { ($0 as NSString).length == expectedLength } ?? false })
        }
        if !replacement.isEmpty { Clipboard.shared.pasteSettled(ok) }
        let after = Log.snippet(read() ?? "<nil>", around: range)
        Log.write("\(tag): " + (ok ? "ok (paste fallback)" : "paste fallback failed: \(after)"))
        if PasteOnly.record(kind, triedAccessibility: triedAccessibility, pasted: ok) {
            Log.write("write: \(kind.role)\(kind.classes.isEmpty ? "" : " .\(kind.classes)") in pid \(pid) ignores "
                + "the Accessibility write; later writes there paste at once")
        } else if learnedPasteOnly, !ok {
            PasteOnly.forget(kind)
            Log.write("write: the paste didn't show up either; the next write tries Accessibility again")
        }
        return ok
    }

    static func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Puts `text` on the clipboard and sends ⌘V. The clipboard the user had is saved first and goes back when the
    /// apply ends (`Clipboard`).
    static func pasteNow(_ text: String) {
        Clipboard.shared.paste(text)
        postKey(9, flags: .maskCommand)  // 9 = V
    }

    /// The last `replace` pasted and neither ⌘V nor the app's Paste menu item reached the field (another app may
    /// hold ⌘V as a global shortcut, such as a clipboard manager). Read by the apply's error message. Main thread.
    nonisolated(unsafe) static var lastPasteBlocked = false

    /// Pastes `text` over the proven selection and reports whether it showed up (`landed`). ⌘V goes first; when it
    /// doesn't show up (another app holds ⌘V as a global shortcut: a clipboard manager's "paste from history"
    /// takes the key before the app sees it), the app's own Paste menu item is pressed through Accessibility, which
    /// no shortcut can catch. An app where only the menu worked uses the menu first from then on (`MenuPaste`), so
    /// the wait for ⌘V is paid once.
    ///
    /// Never two pastes in one field: the second route runs only after `settle` saw the field stay exactly as before
    /// for a grace period (a paste that shows up late counts as the first route's success) and `readyForSecondTry`
    /// proved focus, front app and selection again; a menu press that timed out (the app may still run it) never
    /// gets ⌘V after it; and a second route counts only when the text changed by exactly one paste (`onePaste`).
    /// The key guard is touched before each slow step, so it never takes the apply for stuck (`KeyGuardPolicy`).
    private static func paste(_ text: String, pid: pid_t, tag: String, landed: () -> Bool,
                              settle: () -> PasteSettle, readyForSecondTry: () -> Bool,
                              onePaste: () -> Bool) -> Bool {
        func viaKeys() -> Bool {
            KeyGuard.shared.touch()
            pasteNow(text)
            return landed()
        }
        func viaMenu() -> MenuPasteResult {
            KeyGuard.shared.touch()
            guard let item = MenuPaste.item(pid: pid) else {
                Log.write("\(tag): no Paste menu item found in pid \(pid)")
                return .noItem
            }
            KeyGuard.shared.touch()
            Clipboard.shared.ensure(text)
            AXUIElementSetMessagingTimeout(item, 1.0)
            let start = Date()
            let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            Log.write("\(tag): pressed the app's Paste menu item (\(ms) ms\(result == .success ? "" : ", AX error \(result.rawValue)"))")
            KeyGuard.shared.touch()
            if landed() { return .landed }
            return result == .cannotComplete ? .mayLandLate : .failed
        }
        /// After a route that didn't show up in time. `late`: it showed up during the grace period after all.
        func mayTrySecond(late: inout Bool) -> Bool {
            KeyGuard.shared.touch()
            switch settle() {
            case .landedLate:
                Log.write("\(tag): the paste showed up late; no second try")
                late = true
                return false
            case .changed:
                Log.write("\(tag): the field changed after the paste; no second try")
                return false
            case .quiet:
                KeyGuard.shared.touch()
                return readyForSecondTry()
            }
        }
        func secondCounts(_ route: String) -> Bool {
            guard onePaste() else {
                Log.write("\(tag): the \(route) paste showed up, but the text changed by more than one paste; reported as failed")
                return false
            }
            return true
        }

        var late = false
        if MenuPaste.prefersMenu(pid: pid) {
            switch viaMenu() {
            case .landed:
                return true
            case .mayLandLate:
                Log.write("\(tag): the menu press timed out and may still run; no ⌘V after it")
                return false
            case .failed, .noItem:
                break
            }
            guard mayTrySecond(late: &late) else { return late }
            guard viaKeys() else {
                lastPasteBlocked = true
                return false
            }
            guard secondCounts("⌘V") else { return false }
            MenuPaste.forget(pid: pid)
            Log.write("\(tag): ⌘V worked again in pid \(pid); later pastes there send ⌘V first")
            return true
        }

        if viaKeys() { return true }
        Log.write("\(tag): ⌘V didn't show up in the field; trying the app's Paste menu item after a grace period")
        guard mayTrySecond(late: &late) else { return late }
        guard viaMenu() == .landed else {
            lastPasteBlocked = true
            return false
        }
        guard secondCounts("menu") else { return false }
        MenuPaste.learn(pid: pid)
        Log.write("\(tag): ok through the Paste menu item; another app may hold ⌘V. Later pastes in pid \(pid) use the menu first")
        return true
    }

    enum PasteSettle { case quiet, landedLate, changed }
    private enum MenuPasteResult { case landed, failed, mayLandLate, noItem }

    private static func frontmostName() -> String {
        NSWorkspace.shared.frontmostApplication.map { $0.bundleIdentifier ?? $0.localizedName ?? "pid \($0.processIdentifier)" } ?? "none"
    }
}

/// The app's own Paste menu item (the item whose shortcut is ⌘V with no other modifier, so any interface language
/// works), pressed through Accessibility when ⌘V doesn't reach the field. Apps where only the menu worked are
/// remembered while Grammar runs and use it first; a process that quits is forgotten.
