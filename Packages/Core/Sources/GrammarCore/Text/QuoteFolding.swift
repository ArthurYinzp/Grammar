import Foundation

/// Apps that turn typed or pasted quotes into curly ones (Slack turns a pasted "doesn't" into "doesn’t",
/// 2026-11-22): a write that went in reads back with other quotes. Comparisons that verify a write fold them, so
/// that swap isn't taken for a failed write. Every quote is one UTF-16 unit on both sides, so offsets don't move.
/// A no-break space folds to a plain space: Safari turns the trailing space of a pasted "The second " into
/// U+00A0 (2026-11-23), and Apply all stopped there although the fix went in.
public enum QuoteFolding {
    /// `s` with curly single and double quotes and no-break spaces folded to ASCII equivalents (1:1 UTF-16).
    public static func fold(_ s: String) -> String {
        apply(s, map: writeMap)
    }

    /// `s` with curly quotes, apostrophes and prime characters folded to straight quotes (1:1 UTF-16, preserves NBSP).
    public static func foldQuotes(_ s: String) -> String {
        apply(s, map: quoteMap)
    }

    private static func apply(_ s: String, map: [Unicode.Scalar: Unicode.Scalar]) -> String {
        guard s.unicodeScalars.contains(where: { map[$0] != nil }) else { return s }
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars { out.append(map[u] ?? u) }
        return String(out)
    }

    private static let writeMap: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
        "\u{00A0}": " ",
    ]

    private static let quoteMap: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{2018}": "'", "\u{2019}": "'", "\u{201B}": "'", "\u{2032}": "'",
        "\u{201C}": "\"", "\u{201D}": "\"", "\u{201F}": "\"", "\u{2033}": "\"",
    ]
}
