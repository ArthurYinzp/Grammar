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
