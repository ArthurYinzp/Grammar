import Foundation
import GrammarCore

/// The paragraph the caret is in.
public enum ParagraphLocator {
    /// Its range in `text` without the whitespace around it and without a list label, or nil when there is nothing to
    /// work on: no paragraph there, hardly any words, not English, or inside `code` (`CodeDetector.blocks`).
    public static func paragraph(at caret: Int, in text: String, code: [NSRange] = []) -> NSRange? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        let whole = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        guard let chunk = ParagraphSplitter.paragraphs(in: ns.substring(with: whole)).first else { return nil }
        var r = NSRange(location: whole.location + chunk.location, length: chunk.length)
        let label = ParagraphLabels.length(in: ns.substring(with: r))
        r = NSRange(location: r.location + label, length: r.length - label)
        guard r.length >= 20, AdvancedCheck.isEnglish(ns.substring(with: r)),
              !code.contains(where: { NSIntersectionRange($0, r).length > 0 }) else { return nil }
        return r
    }
}
