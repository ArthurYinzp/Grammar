import AppKit
import ApplicationServices
import GrammarCore

/// One element is the whole text: every app before multi-field documents, unchanged. Each call is the
/// `AX` function the flow called before surfaces existed.
final class SingleFieldSurface: TextSurface {
    let element: AXUIElement
    /// The element whose visible part clips the underlines, when the field's own frame is smaller than the text it
    /// shows (a code editor's input area is one line at the caret, `MonacoStrategy`). Nil: the field itself.
    let clip: AXUIElement?

    init(_ element: AXUIElement, clip: AXUIElement? = nil) {
        self.element = element
        self.clip = clip
    }

    var anchor: AXUIElement { element }
    var valueElements: [AXUIElement] { [element] }
    var lifeElements: [AXUIElement] { [element] }
    var placesCaretAfterReview: Bool { true }

    /// List labels at a line start are left alone: Chromium rich editors put the list marker into the value
    /// ("• First item" on x.com, probed 2026-11-22), and the model offers to drop or reword it. A typed label
    /// keeps its fixes too: an edit that keeps the label is cut to start after it.
    func writableEdits(_ edits: [Edit], in text: String, scopeLocation: Int) -> [Edit] {
        ParagraphLabels.trim(edits, in: text, scopeLocation: scopeLocation)
    }

    func text() -> String? { AX.text(element) }
    func selection() -> NSRange? { AX.selection(element) }
    func select(_ range: NSRange, in text: String) -> Bool { AX.select(element, range, in: text) }
    func bounds(_ range: NSRange, text: String) -> CGRect? { AX.bounds(element, range, text: text) }
    func lineRects(_ range: NSRange, in text: String) -> [CGRect]? { AX.lineRects(element, range: range, in: text) }
    func hasTextBounds(text: String, visible: NSRange?) -> Bool { AX.hasTextBounds(element, text: text, visible: visible) }
    func visibleCharacterRange() -> NSRange? { AX.visibleCharacterRange(element) }
    func visibleFrame() -> CGRect? { AX.visibleFrame(clip ?? element) }
    func frame() -> CGRect? { AX.frame(element) }
    func isOneTextRun(_ range: NSRange, text: String) -> Bool { AX.isOneTextRun(element, range, text: text) }

    /// When the field's text follows the scroll (learned at runtime, e.g. Obsidian CodeMirror), refuses to write
    /// unless the field still holds `expected`. Otherwise `AX.replace` checks the original is still at `range`.
    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void, heartbeat: () -> Void) -> WriteOutcome {
        if textFollowsScroll, text() != expected {
            Log.write("edit @\(range.location)+\(range.length) \(Log.pair(original, replacement)): "
                      + "the scroll-following field changed since the check; not written")
            return .textChanged
        }
        return AX.replace(in: element, pid: pid, range: range, original: original, replacement: replacement,
                          pasteOnly: pasteOnly, beforeKeystroke: beforeKeystroke, heartbeat: heartbeat)
    }
    /// Chrome editors sometimes won't select one fix's range (Slack, 2026-11-22: "there" → "their" at the end of
    /// a list item stopped Apply all after 34 of 45 writes). The field is proven unchanged then, so Apply all skips
    /// that fix and goes on.
    var skipsUntouchedFailuresInApplyAll: Bool { true }
    /// False until the review sees the field's text change with a scroll (`learnTextFollowsScroll`): editors that
    /// keep only the lines near the screen in their field, such as Obsidian's CodeMirror.
    var textFollowsScroll: Bool { ScrollFollowingFields.contains(element) }
    func carry(_ list: inout FixList, to now: String) -> [Int: Int]? { nil }
    func learnTextFollowsScroll() { ScrollFollowingFields.add(element) }

    func owns(_ el: AXUIElement) -> Bool { CFEqual(el, element) }
    func isFocused(pid: pid_t) -> Bool { AX.isFocused(element, pid: pid) }
    var isSecure: Bool { AX.isSecureField(element) }

    private var lateCache: Bool?
    /// A field with no bounds of its own (`AXBoundsForRange` empty) that isn't an editable web area: it's measured
    /// through its text leaves (`AX.bounds`), which is how Chromium and Electron editors work. Decided once, on
    /// the first non-empty text.
    var settlesLate: Bool {
        if let lateCache { return lateCache }
        guard let t = AX.text(element), !t.isEmpty else { return false }
        let first = (t as NSString).rangeOfComposedCharacterSequence(at: 0)
        let late = !AX.isEditableWebArea(element) && AX.nativeBounds(element, first) == nil
        lateCache = late
        return late
    }
}

/// Fields whose text was seen to follow the scroll, so a new surface for the same field (the next check, the next
/// review) knows it at once. The last 32, compared with `CFEqual`.
enum ScrollFollowingFields {
    private static let buffer = AXElementRingBuffer(capacity: 32, cleanupKey: "ScrollFollowingFields")

    static func contains(_ el: AXUIElement) -> Bool { buffer.contains(el) }
    static func add(_ el: AXUIElement) { buffer.add(el) }
    static func reset() { buffer.removeAll() }
}
