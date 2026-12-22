import Foundation

/// What a popup shows for one fix: "old → new", trimmed. An empty `new` is a deletion, an empty `old` an insertion.
public struct FixSwap: Equatable, Sendable {
    public var old: String
    public var new: String

    public init(old: String, new: String) {
        self.old = old
        self.new = new
    }
}

public enum FixDisplay {
    /// The swap for `edit`, whose range is relative to `text`. When neither side has a letter or digit
    /// (an added comma, a removed full stop), the word the change touches is added to both sides, so an
    /// inserted comma reads "Hello → Hello," instead of "+ ,".
    public static func swap(for edit: Edit, in text: String) -> FixSwap {
        var old = edit.original, new = edit.replacement
        if !hasWordCharacter(old), !hasWordCharacter(new) {
            let ns = text as NSString
            let start = min(max(0, edit.range.location), ns.length)
            let end = min(max(start, NSMaxRange(edit.range)), ns.length)
            let left = String(String(ns.substring(to: start).reversed().prefix(while: isWordCharacter)).reversed())
            if !left.isEmpty {
                old = left + old
                new = left + new
            } else {
                let right = String(ns.substring(from: end).prefix(while: isWordCharacter))
                old += right
                new += right
            }
        }
        let ws = CharacterSet.whitespacesAndNewlines
        return FixSwap(old: old.trimmingCharacters(in: ws), new: new.trimmingCharacters(in: ws))
    }

    /// The UTF-16 range to underline (or flash) for the span `range` of `text`: the span trimmed of
    /// whitespace. When it has no letter or digit (an insertion, an added comma, a removed full stop, an
    /// extra space), the word it touches is included, the one on the left first, like `swap`, so there is
    /// always something visible to click. Empty only when there is no word next to it either.
    public static func markRange(_ range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        let start = min(max(0, range.location), ns.length)
        let end = min(max(start, NSMaxRange(range)), ns.length)
        var lo = start, hi = end
        if !hasWordCharacter(ns.substring(with: NSRange(location: start, length: end - start))) {
            let left = String(String(ns.substring(to: start).reversed().prefix(while: isWordCharacter)).reversed())
            if !left.isEmpty {
                lo = start - left.utf16.count
            } else {
                hi = end + String(ns.substring(from: end).prefix(while: isWordCharacter)).utf16.count
            }
        }
        // Trim whitespace on both sides (whole composed characters, so emoji stay intact).
        let ws = CharacterSet.whitespacesAndNewlines
        func isSpace(_ r: NSRange) -> Bool {
            ns.substring(with: r).unicodeScalars.allSatisfy { ws.contains($0) }
        }
        while lo < hi {
            let r = ns.rangeOfComposedCharacterSequence(at: lo)
            guard isSpace(r) else { break }
            lo = min(hi, NSMaxRange(r))
        }
        while hi > lo {
            let r = ns.rangeOfComposedCharacterSequence(at: hi - 1)
            guard isSpace(r) else { break }
            hi = max(lo, r.location)
        }
        return NSRange(location: lo, length: hi - lo)
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }
    static func hasWordCharacter(_ s: String) -> Bool { s.contains { $0.isLetter || $0.isNumber } }
}

extension FixList {
    /// The swap the popup shows for fix `index`, against the current `text`.
    public func swap(at index: Int) -> FixSwap? {
        guard fixes.indices.contains(index) else { return nil }
        return FixDisplay.swap(for: fixes[index].edit, in: text)
    }

    /// The range of `text` to underline for fix `index`: its original while pending or skipped, its
    /// replacement once applied (for the applied-word flash). See `FixDisplay.markRange`.
    public func markRange(at index: Int) -> NSRange? {
        guard fixes.indices.contains(index) else { return nil }
        return FixDisplay.markRange(fixes[index].currentRange, in: text)
    }
}
