import AppKit
import ApplicationServices
import GrammarCore

/// Outcome of a verified replacement in a field or surface (`AX.replace` / `TextSurface.replace`), eliminating
/// out-of-band boolean flags (`lastWriteLeftFieldUntouched`, `AX.lastPasteBlocked`).
enum WriteOutcome: Equatable, Sendable {
    /// The edit was written and verified in the field.
    case written
    /// The app could not select the range while the field remained focused and provably unchanged (skippable in Apply All).
    case untouchedSelectionFailed
    /// Focus left the field while it remained unchanged (Apply All must stop rather than skip).
    case untouchedFocusLost
    /// The field's text changed before writing (or no longer held `expected`/`original`).
    case textChanged
    /// Neither ⌘V nor the app's Paste menu item reached the field (e.g. clipboard manager intercepting ⌘V).
    case pasteBlocked
    /// Any other failed write (field unreadable, post-write mismatch, etc.).
    case failed

    var isWritten: Bool { self == .written }
    var isUntouchedSelectionFailure: Bool { self == .untouchedSelectionFailed }
}

/// Behavioural traits that differ across editor/surface types, bundled as one value so decorators forward them cleanly.
struct SurfaceCapabilities: Equatable, Sendable {
    var placesCaretAfterReview = true
    var textFollowsScroll = false
    var settlesLate = false
    var focusGrace: TimeInterval = 0
    var recreatesOffscreenParagraphs = false
    var followsSmallChangesInApplyAll = false
    var skipsUntouchedFailuresInApplyAll = false
    var popupGlidesAfterApply = true
}

/// The text Grammar checks and writes: one field, or one document made of several fields.
///
/// The check flow (the hotkey check, the automatic check, the review session and its watcher) talks to a
/// surface instead of a raw element, so apps that split a document into one element per paragraph (LibreOffice
/// Writer, Notion) can be handled by a surface that joins them (`SegmentMap`), without app checks in the flow.
/// All ranges are UTF-16 and relative to `text()`.
///
/// Every write still goes through `AX.replace` on one real element, with all of its checks.
protocol TextSurface: AnyObject {
    /// The element that had focus when the surface was made. Its window and scroll area place the overlay.
    var anchor: AXUIElement { get }
    /// Every element whose value is part of `text()`: the review watches them for edits.
    var valueElements: [AXUIElement] { get }
    /// Elements whose destruction means the text is gone (the review ends). A document's paragraphs come and
    /// go as it scrolls; only its container going away ends it.
    var lifeElements: [AXUIElement] { get }
    /// After a hotkey review with fixes applied, the caret goes after the checked text (design_code.md §5.7).
    /// A document of paragraph fields leaves the caret where the user put it: its text ends at the last
    /// paragraph on screen, not where the user was writing.
    var placesCaretAfterReview: Bool { get }

    /// The whole text, or nil when it can't be read.
    func text() -> String?
    /// Why `text()` is nil, when the surface knows better than the focused element's role (nil: ask the element).
    var unreadableError: AXError2? { get }
    func selection() -> NSRange?
    /// Selects `range` of `text` and proves it (`AX.select`).
    func select(_ range: NSRange, in text: String) -> Bool
    /// Screen rect (Cocoa) of `range`, or nil.
    func bounds(_ range: NSRange, text: String) -> CGRect?
    /// One screen rect per line for `range`, or nil (`AX.lineRects`).
    func lineRects(_ range: NSRange, in text: String) -> [CGRect]?
    /// Whether the app gives real text bounds here (`AX.hasTextBounds`).
    func hasTextBounds(text: String, visible: NSRange?) -> Bool
    /// The characters on screen, or nil when unknown.
    func visibleCharacterRange() -> NSRange?
    /// The part the user can see, clipped to its scroll area and window (Cocoa), or nil.
    func visibleFrame() -> CGRect?
    /// Screen frame (Cocoa) of the whole surface, or nil.
    func frame() -> CGRect?
    /// `range` of `text` has one formatting run (Apply all groups only such spans).
    func isOneTextRun(_ range: NSRange, text: String) -> Bool
    /// Replaces `range` (holding `original`) with `replacement`; see `AX.replace`. `expected` is the whole text
    /// `range` refers to (what the review believes the surface holds): a surface whose text can change without an
    /// edit (`textFollowsScroll`) refuses to write unless it still holds exactly that.
    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void, heartbeat: () -> Void) -> WriteOutcome
    /// Bundled read-only traits for this surface. Default computes from the individual trait properties so existing
    /// surfaces stay concise while decorator surfaces (`GeckoBlocksSurface`) can forward all traits at once.
    var capabilities: SurfaceCapabilities { get }
    /// The text changes without any edit: the surface lists only what's on screen, so scrolling adds and removes
    /// text (LibreOffice). A live review follows it before measuring (`ReviewController.syncLive`).
    var textFollowsScroll: Bool { get }
    /// Carries `list` (whose text is what the surface held earlier) over to `now`, the surface's current text.
    /// Nil: one text change between the two describes it (`TextChange.between`, `FixList.textEdited`), as for
    /// any field. A document of paragraph fields matches paragraphs by element instead (`FixList.followParagraphs`).
    func carry(_ list: inout FixList, to now: String) -> [Int: Int]?
    /// The review saw this surface's text change right after a scroll with no key pressed
    /// (`ScrollChangeDetector`): from now on `textFollowsScroll` is true for it (remembered per field).
    func learnTextFollowsScroll()

    /// `el` is part of this surface: focus moving to it stays in the same text.
    func owns(_ el: AXUIElement) -> Bool
    /// The app's focused element is part of this surface.
    func isFocused(pid: pid_t) -> Bool
    /// Some element of the surface is a secure text field.
    var isSecure: Bool { get }
    /// The app reports text positions a moment after it scrolls (Chromium and Electron rich editors, measured
    /// through their text leaves): underlines wait until two measurements agree.
    var settlesLate: Bool { get }
    /// How long focus may sit on something that isn't part of the surface before it counts as left: an editor that
    /// reports a window or a wrapper for a moment between two of its fields (Notion, on a click into another block).
    /// Zero: the first element that isn't ours is a leave.
    var focusGrace: TimeInterval { get }
    /// The app lists only the paragraphs near the screen and builds a paragraph again when it scrolls back into
    /// view (a new element with the same text, Notion): Apply all keeps the fixes of paragraphs that left, by
    /// their text, until they return (`FixList.parksDeparted`). Off where the elements keep their identity.
    var recreatesOffscreenParagraphs: Bool { get }
    /// Apply all follows the document when its text changed by something one small `TextChange` describes
    /// (`carry` answered nil: the same paragraphs, a few characters different, or one paragraph more or fewer at
    /// an edge of the window): the list takes that change (`FixList.textEdited`, fixes it touches leave) and
    /// Apply all goes on. Off: a nil from `carry` stops Apply all (a single field whose text moved with the scroll).
    var followsSmallChangesInApplyAll: Bool { get }
    /// Apply all skips a group whose write failed while the paragraph was verified untouched and still focused.
    var skipsUntouchedFailuresInApplyAll: Bool { get }
    /// `edits` (relative to the checked scope, which starts at `scopeLocation` in `text`) without what the app
    /// won't let anyone select, such as list labels (`ParagraphLabels`). The default changes nothing.
    func writableEdits(_ edits: [Edit], in text: String, scopeLocation: Int) -> [Edit]
    /// After ⇧⏎ / Apply the card (or bubble) stays up and glides to the next fix (design_code.md §5.4). Off: it
    /// hides for the write and pops in on the next fix once the underlines are back, for a surface whose text
    /// jumps after a write (Google Docs moves its text window, so the next word's old place means nothing).
    var popupGlidesAfterApply: Bool { get }
}

extension TextSurface {
    var unreadableError: AXError2? { nil }
    var focusGrace: TimeInterval { 0 }
    var recreatesOffscreenParagraphs: Bool { false }
    var followsSmallChangesInApplyAll: Bool { false }
    var skipsUntouchedFailuresInApplyAll: Bool { false }
    func writableEdits(_ edits: [Edit], in text: String, scopeLocation: Int) -> [Edit] { edits }
    var popupGlidesAfterApply: Bool { true }

    var capabilities: SurfaceCapabilities {
        SurfaceCapabilities(
            placesCaretAfterReview: placesCaretAfterReview,
            textFollowsScroll: textFollowsScroll,
            settlesLate: settlesLate,
            focusGrace: focusGrace,
            recreatesOffscreenParagraphs: recreatesOffscreenParagraphs,
            followsSmallChangesInApplyAll: followsSmallChangesInApplyAll,
            skipsUntouchedFailuresInApplyAll: skipsUntouchedFailuresInApplyAll,
            popupGlidesAfterApply: popupGlidesAfterApply
        )
    }

    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void) -> WriteOutcome {
        replace(pid: pid, range: range, original: original, replacement: replacement, expected: expected,
                pasteOnly: pasteOnly, beforeKeystroke: beforeKeystroke, heartbeat: {})
    }
}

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

/// A way to see a focused element as part of a bigger text (a document of paragraph fields). Strategies look at
/// the shape of the accessibility tree, not at app names; `SurfaceResolver` asks them in order.
protocol SurfaceStrategy {
    /// A short name for the log and the field probe.
    var name: String { get }
    /// A surface around `focused`, or nil when the tree around it doesn't have this strategy's shape.
    func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface?
}

/// Picks the surface for a focused element: the first strategy that recognises the tree around it, else the
/// element by itself (`SingleFieldSurface`), which is how every app worked before.
enum SurfaceResolver {
    /// Tried in order.
    /// `DormantCanvasStrategy` comes first: it only takes an empty scroll area, and hands the element it finds after
    /// waking the app back to this list. `MarkerEditorStrategy` comes last: it only takes a read-only web area.
    static let strategies: [SurfaceStrategy] = [DormantCanvasStrategy(), MirrorStrategy(), SiblingParagraphsStrategy(),
                                                NestedBlocksStrategy(), GeckoBlocksStrategy(), MonacoStrategy(),
                                                MarkerEditorStrategy()]

    static func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface {
        resolve(for: focused, pid: pid).surface
    }

    static func resolve(for focused: AXUIElement, pid: pid_t) -> (name: String, surface: TextSurface) {
        for s in strategies {
            if let surface = s.surface(for: focused, pid: pid) { return (s.name, surface) }
        }
        return ("single field", SingleFieldSurface(focused))
    }

    /// True when `el` is either a standard editable text area or a read-only marker-backed web editor
    /// (`MarkerEditorStrategy`, e.g. Proton Docs / Lexical on Safari 27).
    static func isCheckableElement(_ el: AXUIElement) -> Bool {
        if AX.isEditableTextArea(el) { return true }
        return MarkerEditorStrategy.canRecognize(el)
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

/// Monaco code editors (VS Code and its forks, vscode.dev). The editor keeps the whole text (with screen reader
/// support on, `AXError2.editorHidesText`) in a hidden input area whose frame is one line tall at the caret, while
/// the drawn lines are hidden from Accessibility. The input's text leaf still gives each range a rect where the
/// editor draws it (word wrap off), so the field is measured as usual and only the clip is the editor's viewport
/// (`overflow-guard`), not the one-line frame that left only the caret line underlined. Probed 2026-11-22, VS Code
/// 1.106: leaf rects matched the drawn lines across the whole visible editor. Selections go by index and are proven
/// by the editor's echo (`EchoSelectionFields`): text markers select the right text in Chromium, which the editor
/// then moves, so a paste landed beside the fix.
struct MonacoStrategy: SurfaceStrategy {
    var name: String { "code editor" }

    func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface? {
        guard AX.isMonacoInput(focused) else { return nil }
        var cur = focused
        for _ in 0..<4 {
            guard let parent = AX.element(cur, kAXParentAttribute) else { break }
            if AX.domClasses(parent).contains("overflow-guard") {
                // Only record echo selection once the Monaco container is confirmed.
                EchoSelectionFields.add(focused)
                return SingleFieldSurface(focused, clip: parent)
            }
            cur = parent
        }
        return nil
    }
}
