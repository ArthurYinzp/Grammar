import Foundation

/// The writer's own English level (Settings › Writing › My English level), on the CEFR scale. Rewrites and wording
/// suggestions stay within it, so the result is something the writer could have written and can explain. Corrections
/// of mistakes are never limited by it.
public enum EnglishLevel: String, CaseIterable, Comparable, Codable, Sendable {
    case a2 = "A2", b1 = "B1", b2 = "B2", c1 = "C1", c2 = "C2"

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// One line for the settings row. The IELTS bands are approximate.
    public var detail: String {
        switch self {
        case .a2: String(localized: "Simple sentences about everyday topics.")
        case .b1: String(localized: "Clear, connected text on familiar topics. About IELTS 4.0–5.0.")
        case .b2: String(localized: "Clear, detailed text and arguments. About IELTS 5.5–6.5.")
        case .c1: String(localized: "Well-structured text on complex topics. About IELTS 7.0–8.0.")
        case .c2: String(localized: "Precise, natural writing on any topic. About IELTS 8.5–9.0.")
        }
    }

    /// What a writer at this level uses, for the prompt.
    var usage: String {
        switch self {
        case .a2: "very common everyday words; short simple sentences joined with and, but, because, so; present, past and "
            + "future simple"
        case .b1: "common words; simple sentences and basic when, if, because, which and that clauses; no idioms"
        case .b2: "a good range of common and general academic words; relative clauses, conditionals and passives where "
            + "needed; no rare or literary words"
        case .c1: "a wide vocabulary used precisely; varied complex sentences; no showy or archaic words"
        case .c2: "a full range of vocabulary and grammar, still plain where plain is better"
        }
    }

    /// The lines added to `<writing_context>`. In the user message only: the system prompts stay byte-identical.
    public var promptLines: String {
        "Writer's English level: CEFR \(rawValue) (\(usage))\n"
            + "For rewrites and wording suggestions: write what this person could naturally have written and can explain. "
            + "Keep vocabulary and grammar within that level, keep the writer's voice and meaning, prefer common words to rare "
            + "synonyms, and keep technical terms the text needs. This never limits the correction of mistakes: correct every one."
    }
}
