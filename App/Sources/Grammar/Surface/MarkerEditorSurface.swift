import AppKit
import ApplicationServices
import GrammarCore

/// Web editors that WebKit shows with no text field: the focused element is a read-only `AXWebArea` and the editor
/// is a plain group of paragraph groups, so neither `AXValue` nor `AXSelectedTextRange` exists anywhere. Safari 27.2
/// with Proton Docs (probed 2026-12-04): the editor sits in a frame of its own (`docs-editor.proton.me`), whose web
/// area is focused and holds the caret (`AXSelectedTextMarkerRange`); the root (`.docs-editor-root`) and the
/// paragraphs (`.Lexical__paragraph`) are `AXGroup`s with no value. ⌃⌥G said "Nothing to check in this field."
///
/// Everything goes through WebKit's text markers, asked of the frame's web area (`host`):
/// - text: the string of the root's marker range (`AXTextMarkerRangeForUIElement`);
/// - positions: a marker's offset is the length of the string from the root's start to it, so offsets always agree
///   with `text()` (WebKit's own marker indexes are used only as a first guess and are checked that way);
/// - selection: `AXSelectedTextMarkerRange`, set and proven by the selected text read back;
/// - bounds: `AXBoundsForTextMarkerRange`;
/// - writes: select + paste through `AX.replace` (all of its checks), never the Accessibility write.
final class MarkerEditor {
    /// The web area that holds the editor and answers the marker questions.
    let host: AXUIElement
    /// The editing root: its marker range is the text.
    let root: AXUIElement

    init(host: AXUIElement, root: AXUIElement) {
        self.host = host
        self.root = root
    }

    /// The editor around the caret of `focused` (a web area), when the caret's parent chain has the shape
    /// (`MarkerEditorShape`). Nil otherwise: an ordinary page, or no caret.
    static func find(from focused: AXUIElement) -> MarkerEditor? {
        guard let sel = markerRange(AX.copy(focused, "AXSelectedTextMarkerRange")) else { return nil }
        let start = AXTextMarkerRangeCopyStartMarker(sel)
        guard let leaf = AX.param(focused, "AXUIElementForTextMarker", start), CFGetTypeID(leaf) == AXUIElementGetTypeID()
        else { return nil }
        var chain: [AXUIElement] = []
        var nodes: [MarkerEditorShape.Node] = []
        var cur: AXUIElement? = (leaf as! AXUIElement)
        while let c = cur, chain.count < 40 {
            let role = AX.string(c, kAXRoleAttribute) ?? ""
            chain.append(c)
            nodes.append(MarkerEditorShape.Node(role: role, classes: AX.domClasses(c)))
            if role == MarkerEditorShape.webAreaRole { break }
            cur = AX.element(c, kAXParentAttribute)
        }
        guard let i = MarkerEditorShape.rootIndex(in: nodes), let host = chain.last,
              AX.string(host, kAXRoleAttribute) == MarkerEditorShape.webAreaRole else { return nil }
        return MarkerEditor(host: host, root: chain[i])
    }

    // MARK: Text

    private static func markerRange(_ v: CFTypeRef?) -> AXTextMarkerRange? {
        guard let v, CFGetTypeID(v) == AXTextMarkerRangeGetTypeID() else { return nil }
        return (v as! AXTextMarkerRange)
    }

    private func whole() -> AXTextMarkerRange? {
        Self.markerRange(AX.param(host, "AXTextMarkerRangeForUIElement", root))
    }

    private func string(_ r: AXTextMarkerRange) -> String? {
        AX.param(host, "AXStringForTextMarkerRange", r) as? String
    }

    private func string(from a: AXTextMarker, to b: AXTextMarker) -> String? {
        if CFEqual(a, b) { return "" }
        return string(AXTextMarkerRangeCreate(nil, a, b))
    }

    func text() -> String? { whole().flatMap(string) }

    // MARK: Offsets ↔ markers

    /// The offset of `m` in the text: the length of the string from the root's start to it. With `check`, the rest
    /// (from `m` to the end) must make up the whole, which also rules out a marker outside the root.
    private func offset(of m: AXTextMarker, in w: AXTextMarkerRange, total: Int? = nil) -> Int? {
        let start = AXTextMarkerRangeCopyStartMarker(w)
        guard let head = string(from: start, to: m) else { return nil }
        let n = (head as NSString).length
        if let total {
            guard let tail = string(from: m, to: AXTextMarkerRangeCopyEndMarker(w)),
                  n + (tail as NSString).length == total else { return nil }
        }
        return n
    }

    /// The marker at offset `i` of the text (UTF-16), checked: its offset must be `i`. WebKit's own index is the first
    /// guess (corrected by the difference, as it can count paragraph breaks differently); stepping from the start of
    /// the text leaf that holds `i` is the fallback.
    private func marker(at i: Int, in w: AXTextMarkerRange, length: Int) -> AXTextMarker? {
        let start = AXTextMarkerRangeCopyStartMarker(w)
        if i == 0 { return start }
        if i == length { return AXTextMarkerRangeCopyEndMarker(w) }
        guard i > 0, i < length else { return nil }
        if let base = (AX.param(host, "AXIndexForTextMarker", start) as? NSNumber)?.intValue {
            var target = base + i
            for _ in 0..<4 {
                guard let m = AX.param(host, "AXTextMarkerForIndex", target as CFNumber),
                      CFGetTypeID(m) == AXTextMarkerGetTypeID(),
                      let got = offset(of: m as! AXTextMarker, in: w) else { break }
                if got == i { return (m as! AXTextMarker) }
                target += i - got
            }
        }
        return leafMarker(at: i, in: w)
    }

    private func markerRange(_ range: NSRange, in w: AXTextMarkerRange, length: Int) -> AXTextMarkerRange? {
        guard let a = marker(at: range.location, in: w, length: length) else { return nil }
        if range.length == 0 { return AXTextMarkerRangeCreate(nil, a, a) }
        guard let b = marker(at: NSMaxRange(range), in: w, length: length) else { return nil }
        return AXTextMarkerRangeCreate(nil, a, b)
    }

    /// The marker range of `range` in the current text, or nil.
    private func markerRange(_ range: NSRange) -> AXTextMarkerRange? {
        guard let w = whole(), let t = string(w) else { return nil }
        let length = (t as NSString).length
        guard NSMaxRange(range) <= length else { return nil }
        return markerRange(range, in: w, length: length)
    }

    // Fallback: the text leaves' starts, for one text.
    private var leafCache: (text: String, leaves: [(start: AXTextMarker, offset: Int, length: Int)])?

    private func leafMarker(at i: Int, in w: AXTextMarkerRange) -> AXTextMarker? {
        guard let t = string(w) else { return nil }
        if leafCache?.text != t {
            var leaves: [(AXTextMarker, Int, Int)] = []
            for leaf in textLeaves() {
                guard let r = Self.markerRange(AX.param(host, "AXTextMarkerRangeForUIElement", leaf)),
                      let s = string(r) else { continue }
                let start = AXTextMarkerRangeCopyStartMarker(r)
                guard let o = offset(of: start, in: w) else { continue }
                leaves.append((start, o, (s as NSString).length))
            }
            leafCache = (t, leaves)
        }
        guard let leaf = leafCache?.leaves.last(where: { $0.offset <= i && i <= $0.offset + $0.length }) else { return nil }
        var m = leaf.start
        var n = leaf.offset
        var steps = 0
        while n < i, steps < leaf.length + 8 {
            steps += 1
            guard let next = AX.param(host, "AXNextTextMarkerForTextMarker", m), CFGetTypeID(next) == AXTextMarkerGetTypeID(),
                  let piece = string(from: m, to: next as! AXTextMarker) else { return nil }
            n += (piece as NSString).length
            m = next as! AXTextMarker
        }
        guard n == i, offset(of: m, in: w) == i else { return nil }
        return m
    }

    /// The static-text leaves under the root, in document order (bounded).
    private func textLeaves() -> [AXUIElement] {
        var out: [AXUIElement] = []
        var visited = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard visited < 4000, depth < 40 else { return }
            visited += 1
            if AX.string(el, kAXRoleAttribute) == (kAXStaticTextRole as String) { out.append(el); return }
            for k in (AX.copy(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(k, depth + 1) }
        }
        walk(root, 0)
        return out
    }

    // MARK: Selection

    /// The selection in the text, or nil when it isn't inside the editor.
    func selection() -> NSRange? {
        guard let sel = Self.markerRange(AX.copy(host, "AXSelectedTextMarkerRange")), let w = whole(),
              let t = string(w) else { return nil }
        let total = (t as NSString).length
        let s = AXTextMarkerRangeCopyStartMarker(sel), e = AXTextMarkerRangeCopyEndMarker(sel)
        guard let a = offset(of: s, in: w, total: total) else { return nil }
        if CFEqual(s, e) { return NSRange(location: a, length: 0) }
        guard let b = offset(of: e, in: w, total: total), b >= a else { return nil }
        return NSRange(location: a, length: b - a)
    }

    /// Selects `range` of `text` (the text as just read) and proves it: the selected text read back must be what
    /// `text` holds there. An empty range is proven by first selecting the character next to it, as `AX.select`
    /// does. False when it can't be proven: then nothing may be written.
    func select(_ range: NSRange, in text: String) -> Bool {
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length, let w = whole(), let now = string(w), now == text else { return false }
        var probe = range
        if range.length == 0 {
            guard ns.length > 0 else { return false }
            probe = ns.rangeOfComposedCharacterSequence(at: range.location > 0 ? range.location - 1 : 0)
        }
        let expected = ns.substring(with: probe)
        guard let pr = markerRange(probe, in: w, length: ns.length), set(pr), selectedTextShows(expected) else {
            Log.write("select @\(range.location)+\(range.length): the editor's selection didn't prove out")
            return false
        }
        if probe == range { return true }
        guard let r = markerRange(range, in: w, length: ns.length), set(r) else { return false }
        return selection() == range
    }

    private func set(_ r: AXTextMarkerRange) -> Bool {
        AXUIElementSetAttributeValue(host, "AXSelectedTextMarkerRange" as CFString, r) == .success
    }

    /// The selected marker range's text is `expected` (polled 0.3 s).
    private func selectedTextShows(_ expected: String) -> Bool {
        let deadline = Date().addingTimeInterval(0.3)
        repeat {
            if let sel = Self.markerRange(AX.copy(host, "AXSelectedTextMarkerRange")), string(sel) == expected { return true }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    // MARK: Geometry

    /// Screen rect (Cocoa) of `range`, or nil.
    func bounds(_ range: NSRange) -> CGRect? {
        guard range.length > 0, let r = markerRange(range),
              let v = AX.param(host, kAXBoundsForTextMarkerRangeParameterizedAttribute, r),
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        return AX.cocoa(rect)
    }

    /// The characters inside the host's visible frame: the markers WebKit finds at its corners. Nil when unknown.
    func visibleRange() -> NSRange? {
        guard let clip = AX.visibleFrame(host), let primary = NSScreen.screens.first, let w = whole(), let t = string(w)
        else { return nil }
        let total = (t as NSString).length
        var r = CGRect(x: clip.minX, y: primary.frame.maxY - clip.maxY, width: clip.width, height: clip.height)
        guard let rv = AXValueCreate(.cgRect, &r) else { return nil }
        func at(_ attr: String) -> Int? {
            guard let m = AX.param(host, attr, rv), CFGetTypeID(m) == AXTextMarkerGetTypeID() else { return nil }
            return offset(of: m as! AXTextMarker, in: w, total: total)
        }
        let a = at("AXStartTextMarkerForBounds") ?? 0
        let b = at("AXEndTextMarkerForBounds") ?? total
        guard b > a else { return nil }
        return NSRange(location: a, length: b - a)
    }

    /// `range` of `text` has one set of formatting attributes (spelling marks aside).
    func isOneTextRun(_ range: NSRange, text: String) -> Bool {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, let r = markerRange(range),
              let a = AX.param(host, "AXAttributedStringForTextMarkerRange", r) as? NSAttributedString else { return false }
        return a.string == ns.substring(with: range) && AX.uniform(a)
    }
}

/// The text surface of a `MarkerEditor`: one document read, measured and selected through text markers, written by
/// select + paste.
final class MarkerEditorSurface: TextSurface {
    let editor: MarkerEditor
    /// The element focused when the surface was made (the editor's web area, or a page around it).
    let anchor: AXUIElement

    init(editor: MarkerEditor, anchor: AXUIElement) {
        self.editor = editor
        self.anchor = anchor
    }

    var valueElements: [AXUIElement] { [editor.host] }
    var lifeElements: [AXUIElement] { [editor.host] }
    /// The caret stays where the user put it.
    var placesCaretAfterReview: Bool { false }

    func text() -> String? { editor.text() }
    func selection() -> NSRange? { editor.selection() }
    func select(_ range: NSRange, in text: String) -> Bool { editor.select(range, in: text) }
    func bounds(_ range: NSRange, text: String) -> CGRect? { editor.bounds(range) }

    /// One rect per line: a range that wraps comes back as one tall rect, so it is split by character (as `AX.lineRects`).
    func lineRects(_ range: NSRange, in text: String) -> [CGRect]? {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, let whole = editor.bounds(range) else { return nil }
        let first = ns.rangeOfComposedCharacterSequence(at: range.location)
        guard let f = editor.bounds(first), whole.height > f.height * 1.5 else { return [whole] }
        var lines: [CGRect] = []
        var i = range.location
        while i < NSMaxRange(range) {
            let c = ns.rangeOfComposedCharacterSequence(at: i)
            i = NSMaxRange(c)
            if ns.substring(with: c).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let r = editor.bounds(c) else { continue }
            if let last = lines.last, abs(last.midY - r.midY) < min(last.height, r.height) / 2 {
                lines[lines.count - 1] = last.union(r)
            } else {
                lines.append(r)
            }
        }
        return lines.isEmpty ? [whole] : lines
    }

    /// Two different letters get two different, non-empty rects (as `AX.hasTextBounds`).
    func hasTextBounds(text: String, visible: NSRange?) -> Bool {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var search = visible.map { NSIntersectionRange($0, all) } ?? all
        if ns.rangeOfCharacter(from: .letters, range: search).location == NSNotFound { search = all }
        let f = ns.rangeOfCharacter(from: .letters, range: search)
        guard f.location != NSNotFound else { return false }
        let first = ns.rangeOfComposedCharacterSequence(at: f.location)
        let last = ns.rangeOfComposedCharacterSequence(
            at: ns.rangeOfCharacter(from: .letters, options: .backwards, range: search).location)
        guard let a = editor.bounds(first) else { return false }
        guard last != first else { return true }
        guard let b = editor.bounds(last) else { return false }
        return a != b
    }

    func visibleCharacterRange() -> NSRange? { editor.visibleRange() }
    func visibleFrame() -> CGRect? { AX.visibleFrame(editor.host) }
    func frame() -> CGRect? { AX.frame(editor.host) }
    func isOneTextRun(_ range: NSRange, text: String) -> Bool { editor.isOneTextRun(range, text: text) }

    /// Writes only while the editor still holds exactly `expected`, by select + paste (`AX.replace` with this
    /// surface's reader and selector: the original must be at the range, the selection proven, the editor focused
    /// and Safari in front before the paste, and the text checked after it).
    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void) -> Bool {
        lastWriteLeftFieldUntouched = false
        guard text() == expected else {
            Log.write("edit @\(range.location)+\(range.length) \(Log.pair(original, replacement)): "
                      + "the editor's text changed since the check; not written")
            return false
        }
        let holders = CFEqual(anchor, editor.host) ? [] : [anchor]
        let access = FieldAccess(read: { [editor] in editor.text() },
                                 select: { [editor] r, t in editor.select(r, in: t) })
        return AX.replace(in: editor.host, pid: pid, range: range, original: original, replacement: replacement,
                          pasteOnly: true, beforeKeystroke: beforeKeystroke, focusHolders: holders, access: access,
                          onUntouched: { [self] in lastWriteLeftFieldUntouched = true })
    }

    var textFollowsScroll: Bool { false }
    func carry(_ list: inout FixList, to now: String) -> [Int: Int]? { nil }
    func learnTextFollowsScroll() {}

    func owns(_ el: AXUIElement) -> Bool { CFEqual(el, editor.host) || CFEqual(el, anchor) }
    func isFocused(pid: pid_t) -> Bool {
        guard let f = AX.focusedElement(pid: pid) else { return false }
        return owns(f)
    }
    var isSecure: Bool { false }
    /// Positions come from the page's layout; wait for two measurements to agree after a scroll.
    var settlesLate: Bool { true }

    /// The selection can fail for one fix while the editor stays untouched: Apply all skips that fix.
    var skipsUntouchedFailuresInApplyAll: Bool { true }
    private(set) var lastWriteLeftFieldUntouched = false

    func writableEdits(_ edits: [Edit], in text: String, scopeLocation: Int) -> [Edit] {
        ParagraphLabels.trim(edits, in: text, scopeLocation: scopeLocation)
    }
}

/// A focused web area that isn't editable itself but holds the caret in a web editor with no text field
/// (`MarkerEditorShape`: Lexical blocks in a group, Proton Docs on Safari 27.2). Every other element, and every
/// ordinary page, is left to the next strategy.
struct MarkerEditorStrategy: SurfaceStrategy {
    var name: String { "web editor through text markers" }

    func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface? {
        guard AX.string(focused, kAXRoleAttribute) == MarkerEditorShape.webAreaRole, !AX.isEditableWebArea(focused),
              let editor = MarkerEditor.find(from: focused) else { return nil }
        let length = editor.text().map { ($0 as NSString).length }
        let classes = AX.domClasses(editor.root).prefix(3).joined(separator: ".")
        Log.write("surface: \(name), root .\(classes), \(length.map { "\($0) characters" } ?? "text unreadable")"
                  + (CFEqual(focused, editor.host) ? "" : ", in a frame of the focused page"))
        return MarkerEditorSurface(editor: editor, anchor: focused)
    }
}
