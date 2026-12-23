import AppKit
import ApplicationServices
import GrammarCore

/// Selection, visible range and line rects of a field, in offsets of `AX.text` (`RichText.swift` has the text itself).
extension AX {
    /// `AXSelectedTextRange` in value offsets (a Safari 27 field that counts one break per paragraph is converted,
    /// `WebKitParagraphBreaks`).
    static func selectedRange(_ el: AXUIElement) -> NSRange? {
        guard let v = copy(el, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r),
              r.location >= 0, r.length >= 0, r.location != kCFNotFound, r.location != NSNotFound else { return nil }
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

    /// One screen rect per line for `range` of `text` (the field's current value). A range that wraps comes
    /// back from AX as one tall rect, so it is split by asking for each character and grouping by line.
    /// Nil when AX gives no bounds.
    static func lineRects(_ el: AXUIElement, range: NSRange, in text: String) -> [CGRect]? {
        AXGeometry.lineRects(for: range, in: text) { bounds(el, $0, text: text) }
    }

    /// The app gives real text bounds for `text` in `el`: two different characters get two different, non-empty
    /// rects (some web and Electron fields answer every range with the field's or the caret's rect).
    /// `visible` (the field's visible characters, when known) keeps the probe on screen.
    static func hasTextBounds(_ el: AXUIElement, text: String, visible: NSRange? = nil) -> Bool {
        AXGeometry.hasTextBounds(in: text, visible: visible) { bounds(el, $0, text: text) }
    }

    /// The characters the field shows (`AXVisibleCharacterRange`; for an editable web area, which has none, the
    /// text markers at the corners of its visible frame; for a Chromium rich editor, which reports the whole
    /// field or 0+0, its text leaves on screen). Nil when unknown.
    static func visibleCharacterRange(_ el: AXUIElement) -> NSRange? {
        var reported: NSRange?
        if let v = copy(el, kAXVisibleCharacterRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(v as! AXValue, .cfRange, &r),
               r.location >= 0, r.length > 0, r.location != kCFNotFound, r.location != NSNotFound {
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
            let shouldLog = fallbackLoggedLock.withLock { () -> Bool in
                if let prev = fallbackLogged, CFEqual(prev, el) { return false }
                fallbackLogged = el
                return true
            }
            if shouldLog {
                Log.write("visible range: whole field (\((text as NSString).length) UTF-16); leaves gave none: \(why.suffix(4).joined(separator: "; "))")
            }
        }
        return reported
    }

    /// The last field whose visible range fell back to the whole field (logged once).
    private static let fallbackLoggedLock = NSLock()
    nonisolated(unsafe) private static var fallbackLogged: AXUIElement?
}
