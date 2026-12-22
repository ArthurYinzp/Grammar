import Foundation

public enum FixStatus: Sendable, Equatable {
    case pending, applied, skipped
}

/// Where a fix comes from. A cloud-review fix (`advanced`) is kept across ordinary pipeline passes unless a later
/// local correction overlaps it; otherwise only the next cloud review or a text change replaces it.
public enum FixSource: Sendable, Equatable {
    case local, advanced
    /// A check of `GrammarChecks` other than the pipeline and the dual review (rules, tone, fluency, style guide).
    /// Kept by the pipeline's passes like a review fix; only the next run of the checks replaces it.
    case checks
}

/// Metadata shared by `Finding`, `ReviewFix`, and `Fix` (`ruleID`, `severity`, `confidence`, `alternatives`,
/// `canAutoApply`, `isRemote`, `isUserRule`, `priority`).
public struct FixMeta: Equatable, Sendable {
    public var category: FixCategory
    public var reason: String
    /// Stable id of the check that produced it (`proofread`, `dual-review`, `style-guide`, …).
    public var checkID: String
    /// Rule/model item id when the producer has one (for diagnostics and per-rule evaluation).
    public var ruleID: String?
    public var severity: FixSeverity
    /// Producer score in 0...1. Deterministic rules are 1; LLM values are a ranking signal, not a probability.
    public var confidence: Double
    /// Other replacements proposed for the same span.
    public var alternatives: [String]
    /// False for subjective/high-risk rewrites that should require an explicit per-fix choice.
    public var canAutoApply: Bool
    /// True when the fix came from a cloud LLM rather than an on-device deterministic rule or base pipeline.
    public var isRemote: Bool
    /// True for explicit user-authored rules (Style Guide or custom rules) that outrank model guesses.
    public var isUserRule: Bool
    /// Explicit producer priority used for tie-breaking within the same `ConflictArbiter.Tier`.
    public var priority: Int

    public init(category: FixCategory, reason: String, checkID: String = "", ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.category = category
        self.reason = reason
        self.checkID = checkID
        self.ruleID = ruleID
        self.severity = severity ?? FixSeverity.defaultSeverity(for: category)
        self.confidence = min(1, max(0, confidence))
        self.alternatives = alternatives
        self.canAutoApply = canAutoApply
        self.isRemote = isRemote
        self.isUserRule = isUserRule
        self.priority = priority
    }
}

/// One proposed fix in a check session.
///
/// `edit.range` is always relative to the session's *current* text (`FixList.text`), in UTF-16.
/// For a pending or skipped fix it covers `edit.original`; for an applied fix it starts where
/// `edit.replacement` now sits (see `currentRange`).
public struct Fix: Equatable, Sendable {
    public var edit: Edit
    public var meta: FixMeta
    public var status: FixStatus
    /// Which checker found it: the proofreading pipeline, dual mode's cloud review, or writing checks.
    public var source: FixSource

    public init(edit: Edit, meta: FixMeta, status: FixStatus = .pending, source: FixSource = .local) {
        self.edit = edit
        self.meta = meta
        self.status = status
        self.source = source
    }

    public init(edit: Edit, category: FixCategory, reason: String, status: FixStatus = .pending,
                source: FixSource = .local, checkID: String = "", ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.edit = edit
        self.meta = FixMeta(category: category, reason: reason, checkID: checkID, ruleID: ruleID,
                            severity: severity, confidence: confidence, alternatives: alternatives, canAutoApply: canAutoApply,
                            isRemote: isRemote, isUserRule: isUserRule, priority: priority)
        self.status = status
        self.source = source
    }

    public var category: FixCategory { get { meta.category } set { meta.category = newValue } }
    public var reason: String { get { meta.reason } set { meta.reason = newValue } }
    public var checkID: String { get { meta.checkID } set { meta.checkID = newValue } }
    public var ruleID: String? { get { meta.ruleID } set { meta.ruleID = newValue } }
    public var severity: FixSeverity { get { meta.severity } set { meta.severity = newValue } }
    public var confidence: Double { get { meta.confidence } set { meta.confidence = newValue } }
    public var alternatives: [String] { get { meta.alternatives } set { meta.alternatives = newValue } }
    public var canAutoApply: Bool { get { meta.canAutoApply } set { meta.canAutoApply = newValue } }
    public var isRemote: Bool { get { meta.isRemote } set { meta.isRemote = newValue } }
    public var isUserRule: Bool { get { meta.isUserRule } set { meta.isUserRule = newValue } }
    public var priority: Int { get { meta.priority } set { meta.priority = newValue } }

    /// The UTF-16 range this fix occupies in the current text: the original while pending or
    /// skipped, the replacement once applied (for the applied-word flash).
    public var currentRange: NSRange {
        status == .applied
            ? NSRange(location: edit.range.location, length: edit.replacement.utf16.count)
            : edit.range
    }
}

/// A fix from a review or a check, before it joins a `FixList` (`FixList.mergeReview`).
public struct ReviewFix: Equatable, Sendable {
    public var edit: Edit
    public var meta: FixMeta

    public init(edit: Edit, meta: FixMeta) {
        self.edit = edit
        self.meta = meta
    }

    public init(edit: Edit, category: FixCategory, reason: String, checkID: String = "", ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.edit = edit
        self.meta = FixMeta(category: category, reason: reason, checkID: checkID, ruleID: ruleID,
                            severity: severity, confidence: confidence, alternatives: alternatives, canAutoApply: canAutoApply,
                            isRemote: isRemote, isUserRule: isUserRule, priority: priority)
    }

    public var category: FixCategory { get { meta.category } set { meta.category = newValue } }
    public var reason: String { get { meta.reason } set { meta.reason = newValue } }
    public var checkID: String { get { meta.checkID } set { meta.checkID = newValue } }
    public var ruleID: String? { get { meta.ruleID } set { meta.ruleID = newValue } }
    public var severity: FixSeverity { get { meta.severity } set { meta.severity = newValue } }
    public var confidence: Double { get { meta.confidence } set { meta.confidence = newValue } }
    public var alternatives: [String] { get { meta.alternatives } set { meta.alternatives = newValue } }
    public var canAutoApply: Bool { get { meta.canAutoApply } set { meta.canAutoApply = newValue } }
    public var isRemote: Bool { get { meta.isRemote } set { meta.isRemote = newValue } }
    public var isUserRule: Bool { get { meta.isUserRule } set { meta.isUserRule = newValue } }
    public var priority: Int { get { meta.priority } set { meta.priority = newValue } }
}
