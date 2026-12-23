import Foundation
import GrammarCore

/// The kernel every writing check plugs into. A check reads text and returns `Finding`s (fixes with a verified
/// range, which join the review's `FixList`), an `Insight` (scores, labels, sentence ranges, text: the document
/// panel), or both. What a check is (scope, trigger, engine, where text goes) is data in its `CheckDescriptor`, so
/// the `CheckRegistry` can decide which checks run without knowing any of them.
///
/// All ranges are UTF-16 `NSRange`s in `CheckInput.text`, like everywhere else in Grammar.

/// A check's stable identifier (settings keys, caches, logs).
public struct CheckID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }

    // The pipeline and dual mode (wrapped, behaviour unchanged).
    public static let proofread: CheckID = "proofread"
    public static let dualReview: CheckID = "dual-review"
    // Offline rules.
    public static let readability: CheckID = "readability"
    public static let inclusive: CheckID = "inclusive"
    public static let citations: CheckID = "citations"
    public static let styleGuide: CheckID = "style-guide"
    public static let email: CheckID = "email"
    public static let writingReports: CheckID = "writing-reports"
    // LLM span checks (one composed request per paragraph while typing).
    public static let tone: CheckID = "tone"
    public static let fluency: CheckID = "fluency"
    public static let clarity: CheckID = "clarity"
    public static let academic: CheckID = "academic"
    public static let translate: CheckID = "translate"
    /// Underlines wording that reads machine-written (`HumanizeSpan`); off by default.
    public static let aiStyle: CheckID = "ai-style"
    // LLM document checks (on demand, document panel).
    public static let toneDetect: CheckID = "tone-detect"
    public static let readerReactions: CheckID = "reader-reactions"
    public static let rubric: CheckID = "rubric"
    public static let paraphrase: CheckID = "paraphrase"
    public static let aiRate: CheckID = "ai-rate"
    public static let emailCompose: CheckID = "email-compose"
    // Academic literature search (GrammarServices).
    public static let similarity: CheckID = "similarity"
}

/// What a check returns.
public enum CheckOutputKind: String, Sendable { case findings, insight, both }

/// How much text one run needs to see. Paragraph checks are cached per paragraph by the `CheckRunner`.
public enum CheckScope: String, Sendable { case sentence, paragraph, document }

/// When a check may run: `asYouType` checks run in the automatic check and live review; `onDemand` only on ⌃⌥G
/// or a button in the document panel.
public enum CheckTrigger: String, Sendable { case asYouType, onDemand }

/// What does the work.
public enum CheckEngine: Equatable, Sendable {
    case rules
    case onDevice
    case cloudLLM
    case external(provider: String)
}

/// Where the text goes. A check that sends text anywhere runs only with the user's switch for it on.
public enum CheckPrivacy: Equatable, Sendable {
    case staysOnMac
    case sendsTo(provider: String)

    public var leavesMac: Bool { self != .staysOnMac }
}

public struct CheckDescriptor: Equatable, Sendable {
    public var id: CheckID
    public var output: CheckOutputKind
    public var scope: CheckScope
    public var trigger: CheckTrigger
    public var engine: CheckEngine
    public var privacy: CheckPrivacy
    /// Wins over lower priorities where findings overlap (`CheckRunner.merge`). The pipeline is 0.
    public var priority: Int
    /// True for explicit user-authored rules (such as the Style Guide) that outrank model suggestions.
    public var isUserRule: Bool

    public init(id: CheckID, output: CheckOutputKind, scope: CheckScope, trigger: CheckTrigger, engine: CheckEngine,
                privacy: CheckPrivacy, priority: Int = 10, isUserRule: Bool = false) {
        self.id = id
        self.output = output
        self.scope = scope
        self.trigger = trigger
        self.engine = engine
        self.privacy = privacy
        self.priority = priority
        self.isUserRule = isUserRule
    }
}

/// The user's writing settings a check may read. Part of the cache key, so a change re-runs cached paragraphs.
public struct CheckContext: Hashable, Sendable {
    public var variant: EnglishVariant
    /// The tone the writing should have (brand tone); nil: only detect.
    public var targetTone: Tone?
    public var citationStyle: CitationStyle?
    public var styleGuide: StyleGuide
    /// Who reads the text ("examiners", "customers"): reader reactions and paraphrase.
    public var audience: String
    /// The marking rubric the user pasted (rubric grader).
    public var rubric: String
    /// Words the writer says are correct. LLM findings touching them are dropped locally.
    public var personalDictionary: PersonalDictionary
    /// Detected writing domain (`.email`, `.academic`, `.chat`, etc.) passed into `<writing_context>`.
    public var domain: WritingDomain?
    /// The writer's own English level (Settings › Writing); nil: not set.
    public var level: EnglishLevel?

    public init(variant: EnglishVariant = .us, targetTone: Tone? = nil, citationStyle: CitationStyle? = nil,
                styleGuide: StyleGuide = StyleGuide(), audience: String = "", rubric: String = "",
                personalDictionary: PersonalDictionary = PersonalDictionary(), domain: WritingDomain? = nil,
                level: EnglishLevel? = nil) {
        self.variant = variant
        self.targetTone = targetTone
        self.citationStyle = citationStyle
        self.styleGuide = styleGuide
        self.audience = audience
        self.rubric = rubric
        self.personalDictionary = personalDictionary
        self.domain = domain
        self.level = level
    }

    /// The core-only context passed to `AdvancedChecker`. Dynamic values go in the user message and cache key;
    /// the system prompt remains stable for provider prefix caching.
    public var advancedContext: AdvancedPromptContext {
        let rules = styleGuide.rules.map { "\($0.phrase) -> \($0.replacement)" } + styleGuide.glossary
        return AdvancedPromptContext(variant: variant, audience: audience, targetTone: targetTone?.rawValue,
                                     citationStyle: citationStyle?.rawValue, styleRules: rules,
                                     personalDictionary: personalDictionary.words.sorted(),
                                     domain: domain, level: level)
    }
}

public struct CheckInput: Sendable {
    public var text: String
    /// Only paragraphs touching this range (what is on screen); nil: everything.
    public var within: NSRange?
    /// Leave code blocks alone (off for a selection).
    public var protectBlocks: Bool
    public var context: CheckContext
    /// Work out insights too. Off while typing: only findings reach the underlines, and a document-wide insight
    /// (readability statistics, the citation report) would be thrown away on every pass.
    public var insights: Bool
    /// Maximum concurrent lanes for paragraph-level checks (e.g. `PowerPolicy.remoteLanes`).
    public var lanes: Int

    public init(text: String, within: NSRange? = nil, protectBlocks: Bool = true, context: CheckContext = CheckContext(),
                insights: Bool = true, lanes: Int = 4) {
        self.text = text
        self.within = within
        self.protectBlocks = protectBlocks
        self.context = context
        self.insights = insights
        self.lanes = max(1, lanes)
    }

    /// The protected ranges of the text (URLs, code, names: `ProtectedTokens`), which no finding may touch.
    public var protected: [NSRange] {
        ProtectedTokens.ranges(in: text, extra: protectBlocks ? CodeDetector.blocks(in: text) : [])
    }
}

/// A fix one check found: a verified edit (the original is in the text at the range) with shared `FixMeta`.
public struct Finding: Equatable, Sendable {
    public var edit: Edit
    public var meta: FixMeta
    public var check: CheckID {
        didSet { meta.checkID = check.rawValue }
    }

    public init(edit: Edit, meta: FixMeta, check: CheckID) {
        var normalized = meta
        normalized.checkID = check.rawValue
        self.edit = edit
        self.meta = normalized
        self.check = check
    }

    public init(edit: Edit, category: FixCategory, reason: String, check: CheckID, ruleID: String? = nil,
                severity: FixSeverity? = nil, confidence: Double = 1,
                alternatives: [String] = [], canAutoApply: Bool = true,
                isRemote: Bool = false, isUserRule: Bool = false, priority: Int = 0) {
        self.edit = edit
        self.meta = FixMeta(category: category, reason: reason, checkID: check.rawValue, ruleID: ruleID,
                            severity: severity, confidence: confidence, alternatives: alternatives,
                            canAutoApply: canAutoApply, isRemote: isRemote, isUserRule: isUserRule,
                            priority: priority)
        self.check = check
    }

    public var category: FixCategory { get { meta.category } set { meta.category = newValue } }
    public var reason: String { get { meta.reason } set { meta.reason = newValue } }
    public var ruleID: String? { get { meta.ruleID } set { meta.ruleID = newValue } }
    public var severity: FixSeverity { get { meta.severity } set { meta.severity = newValue } }
    public var confidence: Double { get { meta.confidence } set { meta.confidence = newValue } }
    public var alternatives: [String] { get { meta.alternatives } set { meta.alternatives = newValue } }
    public var canAutoApply: Bool { get { meta.canAutoApply } set { meta.canAutoApply = newValue } }
    public var isRemote: Bool { get { meta.isRemote } set { meta.isRemote = newValue } }
    public var isUserRule: Bool { get { meta.isUserRule } set { meta.isUserRule = newValue } }
    public var priority: Int { get { meta.priority } set { meta.priority = newValue } }

    /// As the review's `FixList` takes it (`FixList.mergeReview`).
    public var reviewFix: ReviewFix { ReviewFix(edit: edit, meta: meta) }
}

/// What a check says about the text as a whole: the document panel shows it.
public struct Insight: Equatable, Sendable {
    public struct Score: Equatable, Sendable {
        public var id: String
        public var name: String
        /// 0…100, higher is better unless `lowerIsBetter`.
        public var value: Double
        /// What was found, next to the score.
        public var detail: String
        /// What the score means: a tooltip, never on screen.
        public var about: String
        public var lowerIsBetter: Bool

        public init(id: String, name: String, value: Double, detail: String = "", about: String = "",
                    lowerIsBetter: Bool = false) {
            self.id = id
            self.name = name
            self.value = value
            self.detail = detail
            self.about = about
            self.lowerIsBetter = lowerIsBetter
        }
    }

    /// A range of the text with a note ("long sentence", "passive voice", "reads machine-written")
    /// and an optional 0…100 risk/severity score.
    public struct Highlight: Equatable, Sendable {
        public var range: NSRange
        public var kind: String
        public var note: String
        public var score: Int?

        public init(range: NSRange, kind: String, note: String, score: Int? = nil) {
            self.range = range
            self.kind = kind
            self.note = note
            self.score = score
        }
    }

    /// A labelled weight (tone: "Confident" 0.7).
    public struct Label: Equatable, Sendable {
        public var name: String
        public var weight: Double

        public init(name: String, weight: Double) {
            self.name = name
            self.weight = weight
        }
    }

    public var check: CheckID
    public var scores: [Score]
    public var labels: [Label]
    public var highlights: [Highlight]
    /// Free text (reader reactions, a grade's feedback, a paraphrase).
    public var items: [String]

    public init(check: CheckID, scores: [Score] = [], labels: [Label] = [], highlights: [Highlight] = [],
                items: [String] = []) {
        self.check = check
        self.scores = scores
        self.labels = labels
        self.highlights = highlights
        self.items = items
    }

    public var isEmpty: Bool { scores.isEmpty && labels.isEmpty && highlights.isEmpty && items.isEmpty }

    /// The same insight for a text that starts `offset` later (a paragraph inside the field).
    public func shifted(by offset: Int) -> Insight {
        var c = self
        c.highlights = highlights.map { Highlight(range: NSRange(location: $0.range.location + offset, length: $0.range.length),
                                                  kind: $0.kind, note: $0.note, score: $0.score) }
        return c
    }
}

public struct CheckOutput: Equatable, Sendable {
    public var findings: [Finding]
    public var insights: [Insight]
    /// Paragraphs this output speaks for (`FixList.mergeReview`): inside them, `findings` is the whole answer.
    public var covered: [NSRange]
    /// Paragraphs whose answer was unusable.
    public var failed: Int
    /// Requests sent (0 for rules and cache hits).
    public var sent: Int

    public init(findings: [Finding] = [], insights: [Insight] = [], covered: [NSRange] = [], failed: Int = 0, sent: Int = 0) {
        self.findings = findings
        self.insights = insights
        self.covered = covered
        self.failed = failed
        self.sent = sent
    }

    public static let empty = CheckOutput()
}

/// One writing check. Checks are values: no state but caches behind an actor, so the registry can hold them all.
public protocol Check: Sendable {
    var descriptor: CheckDescriptor { get }
    /// Distinguishes two revisions of the same check in `CheckRunner`'s cache. Built-in checks use their ID;
    /// a skill includes a fingerprint of its editable definition.
    var cacheKey: String { get }
    func run(_ input: CheckInput) async throws -> CheckOutput
}

public extension Check {
    var cacheKey: String { descriptor.id.rawValue }
}

/// A check that can look at one paragraph at a time (the runner caches it per paragraph).
public protocol ParagraphCheck: Check {
    /// Findings and insights in `paragraph` (ranges in `paragraph`).
    func runParagraph(_ paragraph: String, context: CheckContext) async throws -> CheckOutput
}

extension ParagraphCheck {
    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let ns = input.text as NSString
        let protected = input.protected
        var out = CheckOutput()
        for p in Paragraphs.ranges(in: input.text, within: input.within) where !ProtectedTokens.covers(protected, p) {
            try Task.checkCancellation()
            let local = try await runParagraph(ns.substring(with: p), context: input.context)
            out.append(local, at: p, protected: protected, in: ns)
        }
        return out
    }
}

extension CheckOutput {
    /// Adds a paragraph's output (ranges in the paragraph) at `p`, dropping findings that touch protected text or
    /// whose original isn't at the range.
    mutating func append(_ local: CheckOutput, at p: NSRange, protected: [NSRange], in text: NSString) {
        if local.failed == 0 { covered.append(p) }
        failed += local.failed
        sent += local.sent
        for var f in local.findings {
            f.edit.range.location += p.location
            guard NSMaxRange(f.edit.range) <= text.length, text.substring(with: f.edit.range) == f.edit.original,
                  !ProtectedTokens.touches(f.edit.range, protected) else { continue }
            findings.append(f)
        }
        insights += local.insights.map { $0.shifted(by: p.location) }
    }
}

/// The paragraphs a check sees: `ParagraphSplitter.paragraphs`, so they line up with the pipeline's `covered`.
public enum Paragraphs {
    public static func ranges(in text: String, within: NSRange? = nil) -> [NSRange] {
        ParagraphSplitter.paragraphs(in: text).filter { p in
            guard let within else { return true }
            if within.length == 0 { return within.location >= p.location && within.location <= NSMaxRange(p) }
            return NSIntersectionRange(p, within).length > 0
        }
    }
}
