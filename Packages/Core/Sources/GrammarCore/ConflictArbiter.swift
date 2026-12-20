import Foundation

/// Deterministic conflict arbitration shared across `FixList` and `CheckRunner`.
///
/// Resolution order (highest wins):
/// 1. User-acted fixes (`applied` / `skipped`) — never overwritten by any checker.
/// 2. Explicit user rules (`isUserRule == true`, e.g. Style Guide or high-priority custom rule).
/// 3. Correctness errors (`severity == .error`: spelling, grammar, punctuation, citation, translation).
///    Within errors: deterministic rule → local pipeline → advanced/remote review → higher confidence → smaller span.
/// 4. Subjective suggestions and preferences (`severity == .suggestion` / `.preference`).
///    Never override tier 2 or tier 3. Within tier 4: higher severity rank → explicit priority → higher confidence
///    → deterministic local rule → smaller span.
public enum ConflictArbiter {
    public enum Tier: Int, Comparable, Sendable {
        case suggestion = 1
        case error = 2
        case userRule = 3
        case userActed = 4

        public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public static func tier(of fix: Fix) -> Tier {
        if fix.status != .pending { return .userActed }
        if fix.isUserRule { return .userRule }
        if fix.severity == .error { return .error }
        return .suggestion
    }

    /// True when `candidate` should beat an overlapping `existing` fix.
    /// Exact ties keep `existing` to avoid UI flicker across incremental passes.
    public static func shouldReplace(candidate: Fix, existing: Fix) -> Bool {
        let ct = tier(of: candidate), et = tier(of: existing)
        if ct != et { return ct > et }
        if ct == .userActed { return false }

        if ct == .error {
            let cs = errorSourceRank(candidate), es = errorSourceRank(existing)
            if cs != es { return cs > es }
        } else {
            if candidate.severity.rank != existing.severity.rank {
                return candidate.severity.rank > existing.severity.rank
            }
            if candidate.priority != existing.priority {
                return candidate.priority > existing.priority
            }
        }

        if candidate.confidence != existing.confidence {
            return candidate.confidence > existing.confidence
        }
        let cDet = !candidate.isRemote && candidate.source != .advanced
        let eDet = !existing.isRemote && existing.source != .advanced
        if cDet != eDet { return cDet }
        // Smaller, more targeted span wins over a sweeping rewrite of equal tier & confidence.
        if candidate.edit.range.length != existing.edit.range.length {
            return candidate.edit.range.length < existing.edit.range.length
        }
        return false
    }

    private static func errorSourceRank(_ fix: Fix) -> Int {
        if fix.isUserRule { return 4 }
        // Deterministic local rules (e.g. bundled grammar/spelling skills) beat probabilistic LLM guesses.
        if fix.source == .checks && !fix.isRemote { return 3 }
        if fix.source == .local { return 2 }
        if fix.source == .advanced { return 1 }
        return 0
    }
}
