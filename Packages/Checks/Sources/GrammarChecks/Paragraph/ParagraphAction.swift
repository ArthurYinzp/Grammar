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
    /// Why it can't do anything with `paragraph`; nil when it can.
    func unavailable(for paragraph: String) -> String?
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
    /// The writer's level the versions were written for; nil: not set.
    public var level: EnglishLevel?
    /// Per version: the new words above that level.
    public var aboveLevel: [[String]]
    /// Per version of an academic rewrite: the longer words it added, which the user may look up.
    public var newTerms: [[String]]

    public init(insight: Insight? = nil, versions: [String] = [], level: EnglishLevel? = nil, aboveLevel: [[String]] = [],
                newTerms: [[String]] = []) {
        self.insight = insight
        self.versions = versions
        self.level = level
        self.aboveLevel = aboveLevel
        self.newTerms = newTerms
    }
}

public enum ParagraphActionError: Error, Equatable, LocalizedError {
    case tooShort, unreadable, noVersion

    public var errorDescription: String? {
        switch self {
        case .tooShort: String(localized: "The paragraph is too short")
        case .unreadable: String(localized: "The answer couldn't be read")
        case .noVersion: String(localized: "No usable version came back")
        }
    }
}

extension ParagraphAction {
    public func unavailable(for paragraph: String) -> String? { nil }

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
