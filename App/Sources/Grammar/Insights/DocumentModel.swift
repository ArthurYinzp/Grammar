import GrammarChecks
import GrammarCore
import SwiftUI

/// What the document panel shows (`InsightsController` fills it).
@MainActor
final class DocumentModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case overview, email, reports, tone, originality, citations, reader, rewrite
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: String(localized: "Overview")
            case .email: String(localized: "Email")
            case .reports: String(localized: "Reports")
            case .tone: String(localized: "Tone")
            case .originality: String(localized: "Originality")
            case .citations: String(localized: "Citations")
            case .reader: String(localized: "Reader and grade")
            case .rewrite: String(localized: "Rewrite")
            }
        }
        var symbol: String {
            switch self {
            case .overview: "gauge.with.dots.needle.33percent"
            case .email: "envelope.open"
            case .reports: "chart.bar.doc.horizontal"
            case .tone: "face.smiling"
            case .originality: "doc.on.doc"
            case .citations: "quote.opening"
            case .reader: "person.crop.circle.badge.questionmark"
            case .rewrite: "arrow.triangle.2.circlepath"
            }
        }
    }

    enum Job: String, Hashable {
        case offline, correctness, tone, reader, rubric, paraphrase, aiRate, originality, citationsFind, emailCompose

        /// The insight its button promises.
        var result: CheckID? {
            switch self {
            case .tone: .toneDetect
            case .reader: .readerReactions
            case .rubric: .rubric
            case .paraphrase: .paraphrase
            case .aiRate: .aiRate
            case .originality: .similarity
            case .offline, .correctness, .citationsFind, .emailCompose: nil
            }
        }
    }

    struct Actions {
        var run: (Job) -> Void = { _ in }
        var highlight: (NSRange) -> Void = { _ in }
        var highlightRisk: (NSRange, AIStyleSignals.SentenceRiskLevel) -> Void = { _, _ in }
        var syncAIHighlights: () -> Void = {}
        var reread: () -> Void = {}
        var findCitations: (String) -> Void = { _ in }
        var applyParaphrase: (String) -> Void = { _ in }
        var copy: (String) -> Void = { _ in }
        var openModels: () -> Void = {}
    }

    struct AIRiskSentence: Identifiable, Equatable {
        var range: NSRange
        var level: AIStyleSignals.SentenceRiskLevel
        var score: Int
        var patternIDs: [String]
        var rewrite: String?
        var id: String { "\(range.location):\(range.length)" }
    }

    var actions = Actions()
    @Published var tab: Tab = .overview
    @Published private(set) var text = ""
    @Published private(set) var offset = 0
    @Published private(set) var app = ""
    @Published private(set) var isSelection = false
    @Published var highlightAIInEditor = true
    @Published var aiHighlightHighOnly = false
    @Published var insights: [CheckID: Insight] = [:]
    @Published var findings: [Finding] = []
    @Published var busy: Set<Job> = []
    @Published var errors: [Job: String] = [:]
    @Published var hasDeepSeek = false
    @Published var llmName = ""
    @Published var llmProvider = "DeepSeek"
    @Published var found: [CitationRecord] = []
    @Published var citationStyle: CitationStyle = .apa
    @Published var citationQuery = ""
    @Published var paraphraseTone: Tone?
    @Published var emailIntent: EmailIntent = .general
    @Published var emailTone: Tone = .neutral
    @Published var emailContextText = ""
    @Published var emailDraftText = ""
    @Published var emailDrafts: [EmailDraftSuggestion] = []
    @Published var emailTips: [String] = []

    /// What the last text put into the two email fields: anything else in them is the user's.
    private var emailParts = (draft: "", context: "")

    /// Another text: everything found in the last one goes. `keepsInput`: what the user typed or pasted stays.
    func reset(text: String, offset: Int, app: String, isSelection: Bool, keepsInput: Bool = false) {
        self.text = text
        self.offset = offset
        self.app = app
        self.isSelection = isSelection
        insights = [:]
        findings = []
        errors = [:]
        found = []
        emailDrafts = []
        emailTips = []
        let split = EmailContextSplitter.split(text)
        if !keepsInput || emailDraftText == emailParts.draft { emailDraftText = split.draft }
        if !keepsInput || emailContextText == emailParts.context { emailContextText = split.quotedContext }
        emailParts = (split.draft, split.quotedContext)
    }

    /// Sentence-level AI risk list returned directly by DeepSeek.
    var aiRiskSentences: [AIRiskSentence] {
        guard let ai = insights[.aiRate] else { return [] }
        let rewrites = findings.filter { $0.category == .aiStyle }
        return ai.highlights.compactMap { h -> AIRiskSentence? in
            let level: AIStyleSignals.SentenceRiskLevel
            switch h.kind {
            case "ai-high": level = .high
            case "ai-medium": level = .medium
            case "ai-low": level = .low
            default: level = .from(score: h.score ?? 65)
            }
            guard level >= .medium else { return nil }
            let score = h.score ?? (level == .high ? 75 : 50)
            let ids = h.note.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let rewrite = rewrites.first { NSIntersectionRange($0.edit.range, h.range).length > 0 }?.edit.replacement
            return AIRiskSentence(range: h.range, level: level, score: score, patternIDs: ids, rewrite: rewrite)
        }
        .sorted { $0.range.location < $1.range.location }
    }

    var visibleAIRiskSentences: [AIRiskSentence] {
        aiHighlightHighOnly ? aiRiskSentences.filter { $0.level == .high } : aiRiskSentences
    }

    /// Where the open tab's text goes.
    var destination: DestinationLine.Destination {
        if tab == .reports { return .thisMac }
        guard hasDeepSeek else { return .needsKey }
        switch tab {
        case .citations: return .sends(String(localized: "Search uses \(llmProvider), Crossref and OpenAlex"))
        case .originality:
            return .sends(DestinationLine.whenRun(llmProvider) + " · " + String(localized: "similarity also uses Crossref and OpenAlex"))
        default: return .sends(DestinationLine.whenRun(llmProvider))
        }
    }

    func needsKey(_ job: Job) {
        errors[job] = String(localized: "Needs a DeepSeek key")
    }

    /// Replaces the suggestions produced by the checks that just ran, keeping every other check's findings.
    func replaceFindings(_ new: [Finding], replacing ids: Set<CheckID>) {
        findings = (findings.filter { !ids.contains($0.check) } + new)
            .sorted { ($0.edit.range.location, $0.edit.range.length) < ($1.edit.range.location, $1.edit.range.length) }
    }

    func snippet(_ r: NSRange) -> String {
        let ns = text as NSString
        guard NSMaxRange(r) <= ns.length else { return "" }
        let s = ns.substring(with: r)
        return s.count > 120 ? String(s.prefix(117)) + "…" : s
    }

    /// The scores of the Overview: correctness from the spelling-and-grammar check and the rules
    /// (`DocumentScores`), then each insight's main score once it ran.
    var overviewScores: [Insight.Score] {
        var out = [DocumentScores.correctness(findings: findings.filter { $0.category != .aiStyle }, text: text)]
        if let r = insights[.readability] { out += r.scores }
        if let e = insights[.email]?.scores.first { out.append(e) }
        if let w = insights[.writingReports]?.scores.first { out.append(w) }
        if let t = insights[.toneDetect]?.labels.first {
            out.append(.init(id: "tone", name: String(localized: "Tone"), value: (t.weight * 100).rounded(), detail: t.name))
        }
        if let a = insights[.aiRate]?.scores.first { out.append(a) }
        if let s = insights[.similarity]?.scores.first { out.append(s) }
        if let c = insights[.citations]?.scores.first { out.append(c) }
        return out
    }
}
