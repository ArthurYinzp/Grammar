import Foundation
import GrammarCore

/// The paragraph the caret is in.
public enum ParagraphLocator {
    /// Why there is nothing to work on at the caret.
    public enum Miss: Error, Equatable {
        case noParagraph, tooShort, notEnglish, code

        public var title: String {
            switch self {
            case .noParagraph: String(localized: "No paragraph at the caret")
            case .tooShort: String(localized: "The paragraph is too short")
            case .notEnglish: String(localized: "Only English is checked")
            case .code: String(localized: "Code is left alone")
            }
        }
    }

    /// Its range in `text` without the whitespace around it and without a list label, or why there is nothing to work on:
    /// no paragraph there, hardly any words, not English, or inside `code` (`CodeDetector.blocks`).
    public static func find(at caret: Int, in text: String, code: [NSRange] = []) -> Result<NSRange, Miss> {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return .failure(.noParagraph) }
        let whole = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        guard let chunk = ParagraphSplitter.paragraphs(in: ns.substring(with: whole)).first else { return .failure(.noParagraph) }
        var r = NSRange(location: whole.location + chunk.location, length: chunk.length)
        let label = ParagraphLabels.length(in: ns.substring(with: r))
        r = NSRange(location: r.location + label, length: r.length - label)
        let paragraph = ns.substring(with: r)
        if code.contains(where: { NSIntersectionRange($0, r).length > 0 }) { return .failure(.code) }
        guard r.length >= 20 else {
            if case .other = LanguageDetector.language(ofChunk: paragraph) { return .failure(.notEnglish) }
            return .failure(.tooShort)
        }
        guard AdvancedCheck.isEnglish(paragraph) else { return .failure(.notEnglish) }
        return .success(r)
    }

    public static func paragraph(at caret: Int, in text: String, code: [NSRange] = []) -> NSRange? {
        try? find(at: caret, in: text, code: code).get()
    }
}
