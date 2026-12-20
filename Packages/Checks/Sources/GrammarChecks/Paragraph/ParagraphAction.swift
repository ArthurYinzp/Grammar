import Foundation
import GrammarCore

/// Something the user can do with one paragraph, from the list beside it: look at it (AI rate, tone, reader
/// reactions) or get other versions of it (rewrites). An action runs only when the user picks it. One file per kind of
/// action; `ParagraphActionRegistry` lists them in order.
public protocol ParagraphAction: Sendable {
    /// Stable: logs and selection.
    var id: String { get }
    var title: String { get }
    /// An SF Symbol name.
    var symbol: String { get }
    var group: ParagraphActionGroup { get }
    /// `paragraph` is one paragraph with no line break at its ends.
    func run(_ paragraph: String, context: CheckContext, client: any JSONCompleting) async throws -> ParagraphActionResult
}

public enum ParagraphActionGroup: String, CaseIterable, Sendable {
    case check, rewrite

    public var title: String {
        switch self {
        case .check: String(localized: "Check")
        case .rewrite: String(localized: "Rewrite")
        }
    }
}

/// What an action found: something to read (`insight`), whole-paragraph replacements (`versions`), or both.
public struct ParagraphActionResult: Equatable, Sendable {
    public var insight: Insight?
    public var versions: [String]

    public init(insight: Insight? = nil, versions: [String] = []) {
        self.insight = insight
        self.versions = versions
    }
}

public enum ParagraphActionError: Error, Equatable, LocalizedError {
    case tooShort, unreadable, noVersion

    public var errorDescription: String? {
        switch self {
        case .tooShort: String(localized: "This paragraph is too short for a useful answer.")
        case .unreadable: String(localized: "The model's answer couldn't be read. Try again.")
        case .noVersion: String(localized: "No usable version came back. Try again.")
        }
    }
}

public struct ParagraphActionRegistry: Sendable {
    public let actions: [any ParagraphAction]

    public init(_ actions: [any ParagraphAction]) { self.actions = actions }

    /// Streamlined quick-action menu: 2 distinct checks + 5 non-overlapping rewrites (no redundant Tone, Fluent,
    /// Simpler, Longer or Confident entries).
    public static let standard = ParagraphActionRegistry(
        [AIRateAction(), ReaderReactionsAction()]
            + [RewriteAction.Style.improve, .shorter, .formal, .casual, .academic].map { RewriteAction($0) })

    public func actions(in group: ParagraphActionGroup) -> [any ParagraphAction] { actions.filter { $0.group == group } }
}

extension ParagraphAction {
    /// Runs one of the document checks on the paragraph.
    func output(of check: any DocumentLLMCheck, on paragraph: String, context: CheckContext) async throws -> CheckOutput {
        let out = try await check.run(CheckInput(text: paragraph, context: context))
        if out.failed > 0 { throw ParagraphActionError.unreadable }
        if out.sent == 0 { throw ParagraphActionError.tooShort }
        return out
    }

    func insight(of check: any DocumentLLMCheck, on paragraph: String, context: CheckContext) async throws -> ParagraphActionResult {
        guard let i = try await output(of: check, on: paragraph, context: context).insights.first, !i.isEmpty else {
            throw ParagraphActionError.unreadable
        }
        return ParagraphActionResult(insight: i)
    }
}

/// The versions of a paragraph that may be offered as its replacement.
public enum ParagraphVersions {
    /// One line each, different from the original and from each other, in English, of a sane length, and still holding
    /// every link, address, code span, mention, number, citation, proper name and personal-dictionary word of the
    /// original.
    public static func usable(_ versions: [String], for original: String,
                              context: AdvancedPromptContext = AdvancedPromptContext()) -> [String] {
        let ns = original as NSString
        let kept = ProtectedTokens.ranges(in: original).map { ns.substring(with: $0) }
        var out: [String] = []
        for v in versions {
            let line = v.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            guard !line.isEmpty, line != original, !out.contains(line), line.utf16.count <= ns.length * 3 + 200,
                  !AdvancedCheck.containsChinese(line) || AdvancedCheck.containsChinese(original),
                  kept.allSatisfy({ line.contains($0) }),
                  SuggestionValidator.preservesFacts(original: original, replacement: line,
                                                      protectedWords: context.personalDictionary) else { continue }
            out.append(line)
        }
        return out
    }
}

/// The paragraph the caret is in.
public enum ParagraphLocator {
    /// Its range in `text` without the whitespace around it and without a list label, or nil when there is nothing to
    /// work on: no paragraph there, hardly any words, not English, or inside `code` (`CodeDetector.blocks`).
    public static func paragraph(at caret: Int, in text: String, code: [NSRange] = []) -> NSRange? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        let whole = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        guard let chunk = ProofreadEngine.chunks(of: ns.substring(with: whole)).first else { return nil }
        var r = NSRange(location: whole.location + chunk.location, length: chunk.length)
        let label = ParagraphLabels.length(in: ns.substring(with: r))
        r = NSRange(location: r.location + label, length: r.length - label)
        guard r.length >= 20, AdvancedCheck.isEnglish(ns.substring(with: r)),
              !code.contains(where: { NSIntersectionRange($0, r).length > 0 }) else { return nil }
        return r
    }
}
