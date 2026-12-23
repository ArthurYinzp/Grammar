import Foundation

/// The unit every check works on: one paragraph. The pipeline, the cloud review and the writing checks all split text
/// here, so the paragraphs they cover line up.
public enum ParagraphSplitter {
    /// The paragraphs (lines) of `text` with letters in them, trimmed: UTF-16 ranges relative to `text`.
    public static func paragraphs(in text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs]) { sub, range, _, _ in
            guard let sub, sub.rangeOfCharacter(from: .letters) != nil else { return }
            // Trim surrounding whitespace so edits don't touch indentation.
            let lead = sub.prefix(while: { $0.isWhitespace }).utf16.count
            let trail = String(sub.reversed().prefix(while: { $0.isWhitespace })).utf16.count
            out.append(NSRange(location: range.location + lead, length: range.length - lead - trail))
        }
        return out
    }
}
