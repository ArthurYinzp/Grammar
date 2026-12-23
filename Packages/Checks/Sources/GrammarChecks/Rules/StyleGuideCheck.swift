import Foundation
import GrammarCore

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
