import Foundation

/// Everything after the model for one piece of text: clean and judge the reply, diff it, apply the settings' filters.
/// `CheckPipeline` is the check itself (what is sent, in which order, and the cache).
public enum ProofreadEngine {
    public enum ChunkOutcome: Equatable, Sendable {
        case unchanged
        case rejected(reason: String)
        /// Edits relative to the chunk.
        case edits([Edit])
    }

    /// Everything after the model for one chunk: clean and judge the reply (`PostFilter`), diff it, and apply
    /// the settings' edit filters (`EditFilter`). `protected`: protected ranges relative to `chunk`; nil
    /// finds them in the chunk. Also used by `eval/filter` to score the settings on recorded model replies.
    public static func process(chunk: String, rawOutput: String, options: CheckOptions,
                               protected: [NSRange]? = nil) -> ChunkOutcome {
        switch PostFilter.judge(input: chunk, rawOutput: rawOutput) {
        case .unchanged:
            // High-confidence rules still run when the model returns the text unchanged. Small models miss
            // basic verb-form errors often enough that delegating these entirely to them is not reliable.
            let edits = Self.edits(chunk: chunk, corrected: chunk, options: options, protected: protected)
            return edits.isEmpty ? .unchanged : .edits(edits)
        case .rejected(let reason): return .rejected(reason: reason)
        case .corrected(let fixed):
            let edits = Self.edits(chunk: chunk, corrected: fixed, options: options, protected: protected)
            return edits.isEmpty ? .unchanged : .edits(edits)
        }
    }

    /// The part of `process` after `PostFilter.judge`: casual mode, diff, and the settings' edit filters on a
    /// corrected text the judge already accepted. `CheckPipeline` runs it on a paragraph it put together from
    /// cached sentences, so both paths filter the same way. `foreign`: ranges relative to `chunk` that aren't
    /// English (`LanguageGate`); edits that touch them are dropped whatever the settings.
    public static func edits(chunk: String, corrected fixed: String, options: CheckOptions,
                             protected: [NSRange]? = nil, foreign: [NSRange] = [],
                             applyRules: Bool = true) -> [Edit] {
        let ruled = applyRules ? GrammarRules.apply(to: fixed) : fixed
        let styled = EditFilter.keepingStyle(original: chunk, corrected: ruled)
        let target = options.casual ? EditFilter.casualText(original: chunk, corrected: styled) : styled
        let raw = Diff.edits(from: chunk, to: target).filter { !ProtectedTokens.touches($0.range, foreign) }
        guard !raw.isEmpty else { return [] }
        let prot = options.protectTokens ? (protected ?? ProtectedTokens.ranges(in: chunk)) : []
        let kept = EditFilter.apply(raw, in: chunk, options: options, protected: prot)
        return options.groupRewrites ? RewriteDetector.group(kept, in: chunk) : kept
    }
}
