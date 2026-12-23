import Foundation
import GrammarCore

/// Rewrites the paragraph in one style: up to three versions. The prompt is the same for every style; the style goes in
/// the user message.
public struct RewriteAction: ParagraphAction {
    public enum Style: String, CaseIterable, Sendable {
        case improve, fluent, simpler, shorter, longer, formal, casual, confident, academic

        var title: String {
            switch self {
            case .improve: String(localized: "Improve")
            case .fluent: String(localized: "More fluent")
            case .simpler: String(localized: "Simpler")
            case .shorter: String(localized: "Shorter")
            case .longer: String(localized: "Longer")
            case .formal: String(localized: "Formal")
            case .casual: String(localized: "Casual")
            case .confident: String(localized: "More confident")
            case .academic: String(localized: "Academic")
            }
        }

        var symbol: String {
            switch self {
            case .improve: "sparkles"
            case .fluent: "water.waves"
            case .simpler: "leaf"
            case .shorter: "arrow.down.right.and.arrow.up.left"
            case .longer: "arrow.up.left.and.arrow.down.right"
            case .formal: "briefcase"
            case .casual: "bubble.left"
            case .confident: "bolt"
            case .academic: "graduationcap"
            }
        }

        var goal: String {
            switch self {
            case .improve: "clearer, more natural and better organised, in the same tone and at about the same length"
            case .fluent: "natural and idiomatic, as a fluent native writer would put it, in the same tone"
            case .simpler: "plain words and short sentences that any reader understands"
            case .shorter: "about half to two thirds of the length, keeping every main point"
            case .longer: "about one and a half times the length, spelling out what the text already implies; add no new "
                + "facts, examples, figures or sources"
            case .formal: "more formal, professional and direct, without needless hedging"
            case .casual: "more relaxed and conversational"
            case .confident: "more confident and direct, without needless hedging; claim nothing stronger than the text supports"
            case .academic: "academic style: precise, objective, no contractions or colloquial wording. Use only established "
                + "academic words in their usual sense and usual collocations, never invented or decorative ones. Keep technical terms, "
                + "abbreviations, and gene, chemical and statistical names as they are. Keep claims exactly as strong or as hedged as "
                + "they are; never turn an association into a cause; add no facts or sources"
            }
        }
    }

    public let style: Style
    /// Word levels, for the writer's own level; nil: only the prompt holds the level.
    let levels: WordLevels?
    /// Whether the system's spelling checker knows a word; nil: not checked.
    let isWord: (@Sendable (String) async -> Bool)?

    public init(_ style: Style, levels: WordLevels? = nil, isWord: (@Sendable (String) async -> Bool)? = nil) {
        self.style = style
        self.levels = levels
        self.isWord = isWord
    }

    public var id: String { "rewrite-" + style.rawValue }
    public var title: String { style.title }
    public var symbol: String { style.symbol }
    public var group: ParagraphActionGroup { .rewrite }

    static let system = "You rewrite one paragraph of English text. " + documentPreamble
        + "Rewrite it to meet the goal named before it. Keep its meaning, facts, names, numbers, citations, links and code "
        + "exactly, correct any mistakes, and keep it one paragraph. Never invent information. Keys: \"versions\": exactly "
        + "3 different rewrites, from closest to the original to freest."

    public func run(_ paragraph: String, context: CheckContext, client: any JSONCompleting) async throws -> ParagraphActionResult {
        typealias Rated = (text: String, problems: RewriteVocabulary.Problems)
        func ask(_ extra: String) async throws -> [Rated] {
            var out: [Rated] = []
            for v in try await versions(of: paragraph, context: context, client: client, extra: extra) {
                out.append((v, await RewriteVocabulary.problems(in: v, original: paragraph, context: context,
                                                                levels: levels, isWord: isWord)))
            }
            return out
        }
        let count = RewriteVocabulary.words(in: paragraph).count
        var best = try await ask("")
        // One retry that names the words, only when a version has too many of them; the better answer stays.
        let bad = best.map(\.problems).filter { $0.isTooMany(for: count) }.reduce(RewriteVocabulary.Problems(), +)
        if !bad.isEmpty {
            do {
                let again = try await ask(bad.retryLine)
                best = best.enumerated().map { i, old in
                    guard again.indices.contains(i), again[i].problems.weight < old.problems.weight else { return old }
                    return again[i]
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The first answer stands.
            }
        }
        // A word nobody knows is never offered.
        var seen = Set<String>()
        best = best.filter { $0.problems.notWords.isEmpty && seen.insert($0.text).inserted }
        guard !best.isEmpty else { throw ParagraphActionError.noVersion }
        return ParagraphActionResult(versions: best.map(\.text), level: context.level, aboveLevel: best.map(\.problems.aboveLevel),
                                     newTerms: style != .academic ? [] : best.map {
                                         Array(RewriteVocabulary.newTerms(in: $0.text, comparedWith: paragraph, levels: levels).prefix(8))
                                     })
    }

    private func versions(of paragraph: String, context: CheckContext, client: any JSONCompleting,
                          extra: String) async throws -> [String] {
        let audience = context.audience.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = context.advancedContext.promptBlock
            + "Goal: \(style.goal)\nSpelling: \(context.variant == .uk ? "British" : "American")\n"
            + (audience.isEmpty ? "" : "Audience: \(audience.prefix(200))\n") + extra + Prompt.user(paragraph)
        let length = paragraph.utf16.count
        let reply = try await client.complete(user: user, system: Self.system, json: true,
                                              maxTokens: min(8192, length * 2 + 1500), outputLimit: length * 8 + 8000)
        guard !reply.truncated, let json = LLMJSON.object(reply.text) else { throw ParagraphActionError.unreadable }
        let versions = ParagraphVersions.usable(LLMJSON.strings(json["versions"]), for: paragraph,
                                                context: context.advancedContext)
        guard !versions.isEmpty else { throw ParagraphActionError.noVersion }
        return Array(versions.prefix(3))
    }
}
