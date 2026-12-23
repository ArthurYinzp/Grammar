import AppKit
import ApplicationServices
import GrammarCore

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

    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void) -> WriteOutcome {
        replace(pid: pid, range: range, original: original, replacement: replacement, expected: expected,
                pasteOnly: pasteOnly, beforeKeystroke: beforeKeystroke, heartbeat: {})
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
