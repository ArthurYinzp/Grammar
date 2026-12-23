import Foundation

/// Finds the text a model quoted. A quote counts only when it occurs exactly once, so it names one verified range.
public enum QuoteLocator {
    /// Where `quote` occurs in `text`, if exactly once; also tried with curly quotes and apostrophes folded.
    public static func uniqueRange(of quote: String, in text: NSString) -> NSRange? {
        if let r = unique(quote, in: text) { return r }
        let folded = QuoteFolding.foldQuotes(text as String) as NSString
        guard folded.length == text.length else { return nil }
        return unique(QuoteFolding.foldQuotes(quote), in: folded)
    }

    private static func unique(_ quote: String, in text: NSString) -> NSRange? {
        let r = text.range(of: quote)
        guard r.location != NSNotFound else { return nil }
        let again = text.range(of: quote, range: NSRange(location: r.location + 1, length: text.length - r.location - 1))
        return again.location == NSNotFound ? r : nil
    }
}
