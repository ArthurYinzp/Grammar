import Foundation

/// Unified deterministic post-guard shared across local proofreading and LLM suggestion paths.
///
/// Builds on `SuggestionValidator` (structural safety, numbers, citations, proper names, personal dictionary)
/// and `EditFilter` (noise/typography, language leaks, UK collective nouns, chat slang, casual mode,
/// Oxford comma, check level) so every engine enforces the same user preferences without drift.
public enum EditGuard {
    /// Minimum self-reported LLM confidence for subjective suggestions/preferences. Correctness errors
    /// (`severity == .error`) are never dropped by this floor.
    public static let minSuggestionConfidence = 0.45

    /// Validates an LLM candidate edit against `options`, `protected`, and `protectedWords`.
    /// When `alreadyValidated` is true, reuses prior structural validation and only re-checks ranges,
    /// `protected`, `protectedWords`, and `EditFilter`.
    public static func validateSuggestion(_ edit: Edit, category: FixCategory, in text: String,
                                          options: CheckOptions, protected: [NSRange] = [],
                                          protectedWords: [String] = [], severity: FixSeverity? = nil,
                                          confidence: Double? = nil, numberRanges: [NSRange]? = nil,
                                          alreadyValidated: Bool = false) -> Edit? {
        if let confidence, confidence < minSuggestionConfidence,
           (severity ?? FixSeverity.defaultSeverity(for: category)) != .error {
            return nil
        }
        var clean: Edit
        if alreadyValidated {
            let activeProtected = options.protectTokens ? protected : []
            guard let checked = SuggestionValidator.revalidateProtected(edit, category: category, in: text,
                                                                      protected: activeProtected,
                                                                      protectedWords: protectedWords) else { return nil }
            clean = checked
        } else {
            let validation = SuggestionValidator.validate(edit, category: category, in: text,
                                                          protected: options.protectTokens ? protected : [],
                                                          protectedWords: protectedWords)
            guard let validated = validation.edit else { return nil }
            clean = validated
        }

        // Translations intentionally replace Chinese with English, so skip English-only noise/slang filters.
        if category == .translation {
            return clean
        }

        let numbers = numberRanges ?? EditFilter.numberRanges(in: text)
        if EditFilter.isNoise(clean, in: text, numbers: numbers) { return nil }
        if EditFilter.leaksLanguage(clean) { return nil }
        if options.variant == .uk, EditFilter.singularizesCollective(clean, in: text) { return nil }
        if EditFilter.expandsSlang(clean) { return nil }
        if options.casual {
            guard let casual = EditFilter.keepLowercaseStarts(clean) else { return nil }
            clean = casual
        }
        if !EditFilter.allowsSerialComma(clean, in: text, oxford: options.oxfordComma) { return nil }
        if !EditFilter.allows(clean, level: options.level, in: text) {
            // Respect explicit category when the LLM classified a mechanical error (e.g. complex grammar)
            // whose diff span alone looks like a rewrite under `FixClassifier`.
            switch options.level {
            case .full:
                break
            case .grammar:
                if category != .grammar && category != .spelling && category != .punctuation {
                    return nil
                }
            case .spelling:
                if category != .spelling {
                    return nil
                }
            }
        }
        return clean
    }

    /// Filters a list of `AdvancedFix` values against the resolved `CheckOptions`, `WritingPolicy`,
    /// protected tokens, and personal dictionary.
    public static func filterAdvanced(_ fixes: [AdvancedFix], in text: String, policy: WritingPolicy,
                                      protected: [NSRange] = [], protectedWords: [String] = [],
                                      alreadyValidated: Bool = false) -> [AdvancedFix] {
        guard !fixes.isEmpty else { return [] }
        let numbers = EditFilter.numberRanges(in: text)
        return fixes.compactMap { fix in
            guard policy.allows(fix.kind) else { return nil }
            guard let clean = validateSuggestion(
                fix.edit, category: fix.kind.category, in: text, options: policy.options,
                protected: protected, protectedWords: protectedWords, severity: fix.severity,
                confidence: fix.confidence, numberRanges: numbers, alreadyValidated: alreadyValidated
            ) else { return nil }
            var out = fix
            out.edit = clean
            return out
        }
    }
}
