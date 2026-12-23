import Foundation

/// English variant (design_code.md §8.2). Picks the session's system prompt (`Prompt.system(for:)`).
/// Respellings between variants are dropped with either variant (`SpellingVariant`).
public enum EnglishVariant: String, CaseIterable, Sendable {
    case us = "US", uk = "UK"
}

/// What picks the session's system prompt (`Prompt.system(for:)`): the English variant. Also the sentence
/// cache's prompt key.
public struct PromptChoice: Hashable, Sendable {
    public var variant: EnglishVariant

    public init(variant: EnglishVariant = .us) {
        self.variant = variant
    }
}

/// How much the check fixes (design_code.md §8.2 "Check for"). Applied by `EditFilter.allows` to the
/// classified edits, so the prompt (and its cache) stays the same for every level.
public enum CheckLevel: String, CaseIterable, Sendable {
    /// Typos, capitalization, repeated words, and apostrophes missing inside a word ("dont" → "don't").
    case spelling
    /// Spelling plus grammar and apostrophe fixes. Drops edits that only add or remove commas, periods,
    /// dashes and similar punctuation.
    case grammar
    /// Everything the model fixes (the benchmarked behavior); without `CheckOptions.wording`, every correction.
    case full
}

/// Settings that change a check. Only `prompt` (the English variant) reaches the model
/// (`Prompt.system(for:)`, fixed for a session); the rest are post-filters on the edits (`EditFilter`), so the
/// prompt cache survives per-app changes such as Casual.
public struct CheckOptions: Sendable, Equatable {
    public var variant: EnglishVariant
    public var level: CheckLevel
    /// With `level` full: also rewrites and wording (Wording suggestions). Off keeps every correction, punctuation
    /// included, and drops those. The lower levels never have them.
    public var wording: Bool
    /// Casual mode (chat apps, or an app set to Casual): keeps the writer's lowercase starts and
    /// missing final periods.
    public var casual: Bool
    /// Drop edits that touch URLs, emails, @mentions, #tags, `code`, paths, identifiers, emoji and
    /// non-Latin words (`ProtectedTokens`).
    public var protectTokens: Bool
    /// The serial (Oxford) comma before the "and" or "or" that ends a list of three or more. Off: an edit
    /// that only adds one is dropped; on: an edit that only removes one is dropped (`EditFilter`).
    /// Settings › Writing › "Oxford comma", default off.
    public var oxfordComma: Bool
    /// A sentence with many changes that belong together is one "Rewrite" fix (`RewriteDetector`).
    public var groupRewrites: Bool
    /// What picks the system prompt.
    public var prompt: PromptChoice {
        PromptChoice(variant: variant)
    }

    public init(variant: EnglishVariant = .us, level: CheckLevel = .full, wording: Bool = true, casual: Bool = false,
                protectTokens: Bool = true, oxfordComma: Bool = false, groupRewrites: Bool = true) {
        self.oxfordComma = oxfordComma
        self.groupRewrites = groupRewrites
        self.variant = variant
        self.level = level
        self.wording = wording
        self.casual = casual
        self.protectTokens = protectTokens
    }

    /// True when text in `language` is never sent and its fixes are dropped: Grammar checks English only, so any
    /// language the detector is sure isn't English. Never for unsure text.
    public func skips(_ language: TextLanguage) -> Bool {
        language != .english && language != .unsure
    }

}
