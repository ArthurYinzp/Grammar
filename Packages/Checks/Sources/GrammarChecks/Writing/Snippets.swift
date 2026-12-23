import Foundation
import GrammarCore

/// Text expansion (Settings › Writing › Snippets): "trigger = expansion", one per line; `\n` in an expansion is a
/// line break. Expanded with the snippet shortcut on the word before the caret.
public struct Snippets: Hashable, Sendable {
    public var items: [String: String]

    public init(_ items: [String: String] = [:]) { self.items = items }

    public static func parse(_ text: String) -> Snippets {
        var items: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            guard let eq = raw.firstIndex(of: "=") else { continue }
            let trigger = raw[..<eq].trimmingCharacters(in: .whitespaces)
            let expansion = raw[raw.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\\n", with: "\n")
            guard !trigger.isEmpty, !trigger.contains(" "), !expansion.isEmpty else { continue }
            items[trigger] = expansion
        }
        return Snippets(items)
    }

    /// The trigger that ends at `caret` (UTF-16) in `text`, with the edit that expands it. The trigger must be a whole
    /// token: the character before it is whitespace or the start of the text.
    public func expansion(in text: String, caret: Int) -> Edit? {
        let ns = text as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        var start = caret
        while start > 0 {
            let c = ns.character(at: start - 1)
            if let u = Unicode.Scalar(c), CharacterSet.whitespacesAndNewlines.contains(u) { break }
            start -= 1
        }
        let r = NSRange(location: start, length: caret - start)
        let word = ns.substring(with: r)
        guard let expansion = items[word] else { return nil }
        return Edit(range: r, original: word, replacement: expansion)
    }
}
