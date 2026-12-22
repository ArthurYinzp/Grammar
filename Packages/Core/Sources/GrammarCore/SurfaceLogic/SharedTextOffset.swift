import Foundation

/// A text field that shows one part of a longer text shared by several fields (`AXSharedTextUIElements`), and counts
/// its positions and selection in that whole text instead of in its own value.
///
/// Microsoft Word 16 for Mac (probed 2026-11-30, a five-page document): every page is an `AXTextArea` whose `AXValue`
/// is that page's text, while `AXBoundsForRange`, `AXSelectedTextRange`, `AXVisibleCharacterRange` and
/// `AXStringForRange` count from the start of the document; the page's start is `AXSharedCharacterRange.location`.
/// On page 2 (shared range 1600+1513) bounds for 0+5 fell on page 1, off screen, and a selection landed there too,
/// so the review had no underlines and Apply all refused its first write. A field whose shared range starts at 0 (a
/// normal field, or a document's first page) counts the same either way and never gets an offset.
///
/// The offset is used only once the field proves it (`proves`): its text read at the shared start is its own
/// value, and read at 0 it is not. A field that fails the proof keeps value offsets, as before.
public struct SharedTextOffset: Equatable, Sendable {
    /// Where the field's value starts in the shared text (UTF-16), above 0.
    public let offset: Int

    public init(offset: Int) {
        self.offset = offset
    }

    /// A range in the field's value → the range its positions and selection take.
    public func shared(_ range: NSRange) -> NSRange {
        NSRange(location: range.location + offset, length: range.length)
    }

    /// A range the field reported (selection, visible range) → the range in its value; nil when it starts before the
    /// field's part of the text (another field holds it). `NSNotFound` (no selection) is passed through.
    public func field(_ range: NSRange) -> NSRange? {
        if range.location == NSNotFound { return range }
        guard range.location >= offset else { return nil }
        return NSRange(location: range.location - offset, length: range.length)
    }

    /// How many UTF-16 units of the value the proof compares: enough to tell two places apart, short enough to read
    /// fast. Never ends inside a surrogate pair.
    public static func sampleLength(of value: String) -> Int {
        let ns = value as NSString
        guard ns.length > 0 else { return 0 }
        return NSMaxRange(ns.rangeOfComposedCharacterSequence(at: min(ns.length, 64) - 1))
    }

    /// True when the field counts in the shared text: its text read at the shared start (`atShared`) is the start
    /// of its value, and read at 0 (`atZero`) it is not. Nil reads, an empty or blank value, and a text that is the
    /// same at both places (can't tell) all fail, so the field keeps value offsets.
    public static func proves(value: String, atShared: String?, atZero: String?) -> Bool {
        let n = sampleLength(of: value)
        guard n > 0 else { return false }
        let sample = (value as NSString).substring(to: n)
        guard !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return atShared == sample && atZero != sample
    }
}
