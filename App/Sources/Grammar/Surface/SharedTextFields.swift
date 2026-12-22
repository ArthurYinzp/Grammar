import AppKit
import ApplicationServices
import GrammarCore

/// Fields that show one part of a text shared by several fields and count their positions and selection in the
/// whole text (Word's pages, `SharedTextOffset` in Core). The `AX` helpers ask `offset(for:)` and convert; every
/// other field keeps value offsets.
///
/// A field gets an offset only when both hold: its `AXSharedCharacterRange` starts above 0, and it proves the
/// counting (`SharedTextOffset.proves`: `AXStringForRange` at the shared start reads its own value, at 0 it doesn't).
/// A field that shares its text with no other field is known never to need one and is not asked again; a field
/// that shares it is asked for its start on every call, because pages before it reflow as the user types.
enum SharedTextFields {
    private struct Verdict { let element: AXUIElement; let counts: Bool }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var verdicts: [Verdict] = []

    /// The offset for `el`, or nil when its offsets are its value's (the usual case).
    static func offset(for el: AXUIElement) -> SharedTextOffset? {
        lock.lock()
        let known = verdicts.first(where: { CFEqual($0.element, el) })?.counts
        lock.unlock()
        if known == false { return nil }
        guard let start = sharedStart(el), start > 0 else {
            // A field with its whole text to itself never gets an offset.
            if known == nil, sharesWithOthers(el) == false { remember(el, counts: false) }
            return nil
        }
        if known == true { return SharedTextOffset(offset: start) }
        guard let counts = decide(el, start: start) else { return nil }
        remember(el, counts: counts)
        return counts ? SharedTextOffset(offset: start) : nil
    }

    /// Nil when inconclusive (e.g. a newly created empty page across a page break) so the verdict isn't poisoned.
    private static func decide(_ el: AXUIElement, start: Int) -> Bool? {
        guard let value = AX.string(el, kAXValueAttribute) else { return nil }
        let n = SharedTextOffset.sampleLength(of: value)
        guard n > 0 else { return nil }
        let atShared = string(el, NSRange(location: start, length: n))
        let atZero = string(el, NSRange(location: 0, length: n))
        guard atShared != nil || atZero != nil else { return nil }
        let counts = SharedTextOffset.proves(value: value, atShared: atShared, atZero: atZero)
        Log.write("shared text: field starts at \(start) of a shared text; "
            + (counts ? "positions and selection count in the shared text, converting offsets"
                      : "positions count like its value (not proven)"))
        return counts
    }

    private static func remember(_ el: AXUIElement, counts: Bool) {
        SurfaceProcessCleanup.register("SharedTextFields") { pid in
            lock.withLock {
                verdicts.removeAll { AXElementRingBuffer.pid(of: $0.element) == pid }
            }
        }
        lock.lock(); defer { lock.unlock() }
        verdicts.removeAll { CFEqual($0.element, el) }
        verdicts.append(Verdict(element: el, counts: counts))
        if verdicts.count > 32 { verdicts.removeFirst(verdicts.count - 32) }
    }

    private static func sharedStart(_ el: AXUIElement) -> Int? {
        guard let v = AX.copy(el, "AXSharedCharacterRange"), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location != kCFNotFound else { return nil }
        return r.location
    }

    /// False when the field shares its text with no other field (or doesn't say), true when it does.
    private static func sharesWithOthers(_ el: AXUIElement) -> Bool {
        guard let list = AX.copy(el, "AXSharedTextUIElements") as? [AXUIElement] else { return false }
        return list.contains { !CFEqual($0, el) }
    }

    private static func string(_ el: AXUIElement, _ range: NSRange) -> String? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let p = AXValueCreate(.cfRange, &cf) else { return nil }
        return AX.param(el, kAXStringForRangeParameterizedAttribute, p) as? String
    }
}
