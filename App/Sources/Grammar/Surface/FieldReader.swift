import AppKit
import ApplicationServices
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

    /// The app the field is in.
    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
    var bundleID: String? { app?.bundleIdentifier }
    /// The app, for the log.
    var appLabel: String { bundleID ?? "pid \(pid)" }
}

/// Reads the focused field: finds the surface around it and takes its text and selection, or says why it can't.
@MainActor
enum FieldReader {
    /// The focused field of the frontmost app `pid`, for something the user asked for. Some apps build their
    /// accessibility tree only once asked (a canvas, Chromium, a code editor): this waits for them without holding the
    /// main thread. After each wait the app must still be in front and no password field may have the keyboard, and
    /// focus is looked up again. Throws `CancellationError` when the user went on to another app meanwhile.
    static func snapshot(pid: pid_t) async throws -> FieldSnapshot {
        let focused = try focusedElement(pid: pid)
        let woken = await CanvasWake.wake(focused, pid: pid, while: { isInFront(pid) })
        try checkStillWanted(pid)
        var field = try open(woken ?? focused, pid: pid)
        if field.text == nil, AX.missingTextError(field.element) == .appHidesText {
            // Chromium and Electron build their tree only after `prepare`: the first read can see a bare window.
            try await pause(0.3, pid: pid)
            if let again = AX.focusedElement(pid: pid) { field = try open(again, pid: pid) }
        }
        if isEmptyCodeEditor(field) {
            // With `editor.accessibilitySupport` on "auto" the editor turns screen reader mode on a moment after
            // `prepare` and only then fills its input area; "off" keeps it empty for good.
            try await pause(0.5, pid: pid)
            if let again = AX.focusedElement(pid: pid) { field = try open(again, pid: pid) }
        }
        return try finish(field, pid: pid)
    }

    /// The same without waiting, for a check nobody asked for: a field that isn't ready is left alone.
    static func snapshotNow(pid: pid_t) throws -> FieldSnapshot {
        try finish(open(focusedElement(pid: pid), pid: pid), pid: pid)
    }

    struct Field {
        let surface: TextSurface
        let text: String?
        var element: AXUIElement { surface.anchor }
    }

    private static func focusedElement(pid: pid_t) throws -> AXUIElement {
        guard AccessibilityAccess.isTrusted(prompt: false) else { throw AXError2.notTrusted }
        // Secure input is system-wide: some app (often a password field or a terminal's
        // "Secure Keyboard Entry") has it on. Don't read anything while it's on.
        if AX.secureInputIsOn { throw AXError2.secureInput }
        guard let el = AX.focusedElement(pid: pid) else { throw AXError2.noFocusedField }
        return el
    }

    /// The text around `el`: it may be one paragraph of a bigger document, so the surface decides what the text is.
    /// Nothing is read from a password field.
    static func open(_ el: AXUIElement, pid: pid_t) throws -> Field {
        if AX.isSecureField(el) { throw AXError2.secureField }
        let surface = SurfaceResolver.surface(for: el, pid: pid)
        if AX.isSecureField(surface.anchor) || surface.isSecure { throw AXError2.secureField }
        return Field(surface: surface, text: surface.text())
    }

    private static func isEmptyCodeEditor(_ field: Field) -> Bool {
        field.text?.allSatisfy(\.isWhitespace) == true && AX.isMonacoInput(field.element)
    }

    private static func finish(_ field: Field, pid: pid_t) throws -> FieldSnapshot {
        if isEmptyCodeEditor(field) {
            Log.write("snapshot: code editor input is empty → \(AXError2.editorHidesText)")
            throw AXError2.editorHidesText
        }
        guard let text = field.text else {
            let error = field.surface.unreadableError ?? AX.missingTextError(field.element)
            Log.write("snapshot: no text, focused role \(AX.string(field.element, kAXRoleAttribute) ?? "none") → \(error)")
            throw error
        }
        return FieldSnapshot(surface: field.surface, pid: pid, text: text, selection: field.surface.selection(),
                             frame: field.surface.frame())
    }

    private static func pause(_ seconds: TimeInterval, pid: pid_t) async throws {
        try await Task.sleep(for: .seconds(seconds))
        try checkStillWanted(pid)
    }

    private static func checkStillWanted(_ pid: pid_t) throws {
        try Task.checkCancellation()
        guard isInFront(pid) else {
            Log.write("snapshot: another app came to the front while waiting; nothing read")
            throw CancellationError()
        }
        if AX.secureInputIsOn { throw AXError2.secureInput }
    }

    private static func isInFront(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// Why a check found no letters, for the log: the focused element (role, subrole, DOM classes, children), which
    /// surface read it, and lengths and ranges only, never text. Tells a wrong element (an empty helper field) from a
    /// field that reports an empty value, or a selection read in the wrong place.
    static func emptyFieldDescription(_ snap: FieldSnapshot, scope: NSRange) -> String {
        let el = snap.element
        let role = AX.string(el, kAXRoleAttribute) ?? "?"
        let subrole = AX.string(el, kAXSubroleAttribute).map { "/\($0)" } ?? ""
        let classes = AX.domClasses(el).prefix(6).joined(separator: " ")
        let children = (AX.copy(el, kAXChildrenAttribute) as? [AXUIElement])?.count ?? 0
        let rawLength = AX.string(el, kAXValueAttribute).map { String(($0 as NSString).length) } ?? "nil"
        let count = (AX.copy(el, kAXNumberOfCharactersAttribute) as? Int).map(String.init) ?? "nil"
        let selection = snap.selection.map { "\($0.location)+\($0.length)" } ?? "none"
        let scoped = (snap.text as NSString).substring(with: scope)
        let blank = scoped.isEmpty ? ", scope empty" : scoped.allSatisfy(\.isWhitespace) ? ", scope whitespace only" : ", scope has no letters"
        return "focused \(role)\(subrole)" + (classes.isEmpty ? "" : " .\(classes)")
            + ", \(children) child(ren), surface \(type(of: snap.surface))"
            + ", text \((snap.text as NSString).length) chars\(blank), AXValue \(rawLength), AXNumberOfCharacters \(count)"
            + ", selection \(selection), scope \(scope.location)+\(scope.length)"
            + ", focus now: \(AX.focusDescription(pid: snap.pid))"
    }
}
