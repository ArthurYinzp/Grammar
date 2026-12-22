import Foundation
import GrammarCore

/// The user's style guide (Settings › Writing › Style guide): "avoid → prefer" rules and glossary terms with their
/// exact spelling, one per line. Lines:
///   `e-mail -> email`            (also `=>` or `→`) the left side is replaced by the right side
///   `GitHub`                     a glossary term: other casings ("github", "Github") become this one
///   `# comment`                  ignored
public struct StyleGuide: Hashable, Sendable, Codable {
    public var rules: [PhraseRule]
    public var glossary: [String]

    public init(rules: [PhraseRule] = [], glossary: [String] = []) {
        self.rules = rules
        self.glossary = glossary
    }

    public var isEmpty: Bool { rules.isEmpty && glossary.isEmpty }

    public static func parse(_ text: String) -> StyleGuide {
        var g = StyleGuide()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let arrow = ["->", "=>", "→"].compactMap({ line.range(of: $0) }).first {
                let avoid = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
                let prefer = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !avoid.isEmpty, avoid != prefer else { continue }
                g.rules.append(PhraseRule(avoid, prefer, String(localized: "Your style guide prefers “\(prefer)”.")))
            } else {
                g.glossary.append(line)
            }
        }
        return g
    }
}

extension PhraseRule: Codable {
    enum CodingKeys: String, CodingKey { case phrase, replacement, reason }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .phrase), try c.decode(String.self, forKey: .replacement),
                  try c.decode(String.self, forKey: .reason))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(phrase, forKey: .phrase)
        try c.encode(replacement, forKey: .replacement)
        try c.encode(reason, forKey: .reason)
    }
}

/// The style guide as a check: its rules and glossary become findings.
public struct StyleGuideCheck: ParagraphCheck {
    public init() {}

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .styleGuide, output: .findings, scope: .paragraph, trigger: .asYouType, engine: .rules,
                        privacy: .staysOnMac, priority: 30, isUserRule: true)
    }

    public func runParagraph(_ paragraph: String, context: CheckContext) async throws -> CheckOutput {
        CheckOutput(findings: Self.findings(in: paragraph, guide: context.styleGuide))
    }

    public static func findings(in text: String, guide: StyleGuide) -> [Finding] {
        var all: [Finding] = []
        for rule in guide.rules {
            for m in rule.matches(in: text) where m.original != m.replacement {
                all.append(Finding(edit: Edit(range: m.range, original: m.original, replacement: m.replacement),
                                   category: .style, reason: rule.reason, check: .styleGuide))
            }
        }
        for term in guide.glossary {
            for m in PhraseRule(term, term, "").matches(in: text) where m.original != term {
                // A term at the start of a sentence may be capitalised; only a different spelling inside is flagged.
                guard m.original.lowercased() == term.lowercased() else { continue }
                all.append(Finding(edit: Edit(range: m.range, original: m.original, replacement: term), category: .style,
                                   reason: String(localized: "Your glossary spells it “\(term)”."), check: .styleGuide))
            }
        }
        return CheckRunner.merge([(0, all)])
    }
}

/// Words the user taught Grammar (Settings › Writing › Personal dictionary): a fix whose original holds one of them
/// as a whole word is never offered, whichever check found it.
public struct PersonalDictionary: Hashable, Sendable, Codable {
    public private(set) var words: Set<String>

    public init(_ words: [String] = []) {
        self.words = Set(words.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    public static func parse(_ text: String) -> PersonalDictionary {
        PersonalDictionary(text.split { $0.isNewline || $0 == "," }.map(String.init))
    }

    public var isEmpty: Bool { words.isEmpty }

    /// True when `original` contains a dictionary word on its own.
    public func protects(_ original: String) -> Bool {
        guard !words.isEmpty else { return false }
        let parts = original.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }
        return parts.contains { part in
            var w = String(part)
            if words.contains(w) { return true }
            for suffix in ["'s", "’s", "'", "’"] where w.hasSuffix(suffix) { w.removeLast(suffix.count) }
            return words.contains(w)
        }
    }

    public func filter(_ edits: [Edit]) -> [Edit] { words.isEmpty ? edits : edits.filter { !protects($0.original) } }

    public func filter(_ findings: [Finding]) -> [Finding] {
        words.isEmpty ? findings : findings.filter { !protects($0.edit.original) }
    }
}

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
