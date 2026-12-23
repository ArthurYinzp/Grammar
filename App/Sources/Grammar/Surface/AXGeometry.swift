import Foundation

/// Shared text-bounds geometry algorithms used by both `AX` and `MarkerEditorSurface`.
enum AXGeometry {
    /// One screen rect per line for `range` of `text`. A wrapping range returns one tall rect, so it is split by
    /// composed character sequence and grouped by line.
    static func lineRects(for range: NSRange, in text: String, bounds: (NSRange) -> CGRect?) -> [CGRect]? {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, let whole = bounds(range) else { return nil }
        let first = ns.rangeOfComposedCharacterSequence(at: range.location)
        guard let f = bounds(first), whole.height > f.height * 1.5 else { return [whole] }
        var lines: [CGRect] = []
        var i = range.location
        while i < NSMaxRange(range) {
            let c = ns.rangeOfComposedCharacterSequence(at: i)
            i = NSMaxRange(c)
            if ns.substring(with: c).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let r = bounds(c) else { continue }
            if let last = lines.last, abs(last.midY - r.midY) < min(last.height, r.height) / 2 {
                lines[lines.count - 1] = last.union(r)
            } else {
                lines.append(r)
            }
        }
        return lines.isEmpty ? [whole] : lines
    }

    /// True when two different letters in `visible` (or `text`) resolve to two different non-empty rects.
    static func hasTextBounds(in text: String, visible: NSRange?, bounds: (NSRange) -> CGRect?) -> Bool {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var search = visible.map { NSIntersectionRange($0, all) } ?? all
        if ns.rangeOfCharacter(from: .letters, range: search).location == NSNotFound { search = all }
        let f = ns.rangeOfCharacter(from: .letters, range: search)
        guard f.location != NSNotFound else { return false }
        let first = ns.rangeOfComposedCharacterSequence(at: f.location)
        let last = ns.rangeOfComposedCharacterSequence(
            at: ns.rangeOfCharacter(from: .letters, options: .backwards, range: search).location)
        guard let a = bounds(first) else { return false }
        guard last != first else { return true }
        guard let b = bounds(last) else { return false }
        return a != b
    }
}
