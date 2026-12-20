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
            case .reader: String(localized: "Reader & Grade")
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

    enum Job: String, Hashable { case offline, correctness, tone, reader, rubric, paraphrase, originality, citationsFind, emailCompose }

    struct Actions {
        var run: (Job) -> Void = { _ in }
        var highlight: (NSRange) -> Void = { _ in }
        var reread: () -> Void = {}
        var findCitations: (String) -> Void = { _ in }
        var applyParaphrase: (String) -> Void = { _ in }
        var copy: (String) -> Void = { _ in }
    }

    var actions = Actions()
    @Published var tab: Tab = .overview
    @Published private(set) var text = ""
    @Published private(set) var offset = 0
    @Published private(set) var app = ""
    @Published private(set) var isSelection = false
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

    func reset(text: String, offset: Int, app: String, isSelection: Bool) {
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
        emailDraftText = split.draft
        emailContextText = split.quotedContext
    }

    func needsKey(_ job: Job) {
        errors[job] = String(localized: "Enable Ollama or add a DeepSeek key in Settings › Models.")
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

struct DocumentPanelView: View {
    @ObservedObject var model: DocumentModel
    @ObservedObject var settings: AppSettings
    @Namespace private var tabNamespace

    var body: some View {
        VStack(spacing: 0) {
            header
            DSSeparator()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.tab {
                    case .overview: overview
                    case .email: email
                    case .reports: reports
                    case .tone: tone
                    case .originality: originality
                    case .citations: citations
                    case .reader: reader
                    case .rewrite: rewrite
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 340, minHeight: 420)
        .background(DS.window)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.isSelection ? String(localized: "Selection in \(model.app)") : model.app)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.text)
                Spacer()
                Button { model.actions.reread() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.dsGhost).help(String(localized: "Read the field again"))
            }
            .padding(.top, 26)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(DocumentModel.Tab.allCases) { t in
                        let selected = model.tab == t
                        Button {
                            withAnimation(DS.Motion.reduceMotion ? nil : DS.Motion.glassSpring) {
                                model.tab = t
                            }
                        } label: {
                            Label(t.title, systemImage: t.symbol)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(DS.controlOn)
                                            .shadow(color: DS.thumbShadow, radius: 1.5, x: 0, y: 1)
                                            .overlay(Capsule().stroke(DS.thumbRing, lineWidth: 0.5))
                                            .matchedGeometryEffect(id: "docTab", in: tabNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? DS.text : DS.textSecondary)
                    }
                }
                .padding(2)
                .background(Capsule().fill(DS.control))
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    // MARK: Parts

    private func scoreRow(_ s: Insight.Score) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.name).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.text)
                Spacer()
                Text("\(Int(s.value))").font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DS.text)
            }
            DSMeter(value: (s.lowerIsBetter ? 100 - s.value : s.value) / 100)
            if !s.detail.isEmpty {
                Text(s.detail).font(.system(size: 11)).foregroundStyle(DS.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func highlights(_ list: [Insight.Highlight]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(list.indices, id: \.self) { i in
                let h = list[i]
                Button { model.actions.highlight(h.range) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.snippet(h.range)).font(.system(size: 12)).foregroundStyle(DS.text)
                            .multilineTextAlignment(.leading)
                        if !h.note.isEmpty {
                            Text(h.note).font(.system(size: 11)).foregroundStyle(DS.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
                }
                .buttonStyle(.plain)
                .help(String(localized: "Show in the field"))
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.textSecondary).textCase(.uppercase)
    }

    @ViewBuilder
    private func runButton(_ title: String, _ job: DocumentModel.Job, sends: String?) -> some View {
        HStack(spacing: 8) {
            Button(title) { model.actions.run(job) }.buttonStyle(.dsPrimary).disabled(model.busy.contains(job))
            if model.busy.contains(job) { DSSpinner() }
        }
        if let sends {
            Label(sends, systemImage: "cloud").font(.system(size: 10)).foregroundStyle(DS.textTertiary)
        }
        if let e = model.errors[job] {
            Text(e).font(.system(size: 11)).foregroundStyle(DS.catPunctuation).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sendsLLM: String { String(localized: "Sends the text to \(model.llmProvider) (\(model.llmName))") }

    // MARK: Tabs

    @ViewBuilder private var email: some View {
        section(String(localized: "Email writing & reply"))
        Text(emailHasContext
             ? String(localized: "Suggest replies using the other person's email and your notes.")
             : String(localized: "Polish your draft or paste the email you're replying to for tailored suggestions."))
            .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Other person's email / context (optional)")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(DS.textSecondary)
                Spacer()
                if !model.emailContextText.isEmpty {
                    Button("Clear") { model.emailContextText = "" }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(DS.textSecondary)
                }
            }
            TextEditor(text: $model.emailContextText)
                .font(.system(size: 11))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 56, maxHeight: 110)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(DS.group))
        }

        HStack(spacing: 8) {
            Picker("Goal", selection: $model.emailIntent) {
                ForEach(EmailIntent.allCases) { intent in
                    Text(intent.title).tag(intent)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            Picker("Tone", selection: $model.emailTone) {
                ForEach([Tone.neutral, .formal, .friendly, .direct, .empathetic], id: \.self) { t in
                    Text(t.title).tag(t)
                }
            }
            .labelsHidden()
            .controlSize(.small)
        }

        runButton(emailHasContext
                  ? String(localized: "Suggest replies")
                  : String(localized: "Suggest wording"),
                  .emailCompose,
                  sends: model.hasDeepSeek ? sendsLLM : nil)

        if !model.emailTips.isEmpty {
            section(String(localized: "Writing tips"))
            ForEach(model.emailTips.indices, id: \.self) { i in
                Label(model.emailTips[i], systemImage: "lightbulb")
                    .font(.system(size: 11)).foregroundStyle(DS.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if !model.emailDrafts.isEmpty {
            section(String(localized: "Suggested drafts"))
            ForEach(model.emailDrafts) { draft in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(draft.label)
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.text)
                        if !draft.tone.isEmpty {
                            Text(draft.tone.capitalized)
                                .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
                        }
                        Spacer()
                        Button("Copy") { model.actions.copy(draft.body) }
                            .buttonStyle(.ds(.secondary, small: true))
                        Button("Replace") { model.actions.applyParaphrase(draft.body) }
                            .buttonStyle(.ds(.primary, small: true))
                    }
                    if let subject = draft.subject, !subject.isEmpty {
                        Text("Subject: \(subject)")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                    }
                    Text(draft.body)
                        .font(.system(size: 12)).foregroundStyle(DS.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
            }
        }

        DSSeparator().padding(.vertical, 4)

        if let e = model.insights[.email] {
            section(String(localized: "Local email report"))
            ForEach(e.scores.indices, id: \.self) { i in scoreRow(e.scores[i]) }
            if !e.items.isEmpty {
                section(String(localized: "Email suggestions"))
                ForEach(e.items.indices, id: \.self) { i in
                    Label(e.items[i], systemImage: "arrow.up.right")
                        .font(.system(size: 11)).foregroundStyle(DS.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !e.highlights.isEmpty {
                section(String(localized: "Where to look"))
                highlights(e.highlights)
            }
        } else {
            Text("This doesn't look like an email. For an email report, check text with a Subject line or both a greeting and a sign-off.")
                .font(.system(size: 11)).foregroundStyle(DS.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        Text("Local report stays on this Mac. Reply suggestions run only when you click the button.")
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary).fixedSize(horizontal: false, vertical: true)
    }

    private var emailHasContext: Bool {
        !model.emailContextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var reports: some View {
        if let r = model.insights[.writingReports] {
            ForEach(r.scores.indices, id: \.self) { i in scoreRow(r.scores[i]) }
            if !r.items.isEmpty {
                section(String(localized: "Summary"))
                ForEach(r.items.indices, id: \.self) { i in
                    Text(r.items[i]).font(.system(size: 11)).foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !r.highlights.isEmpty {
                section(String(localized: "Sentences and phrases to review"))
                highlights(r.highlights)
            }
        } else {
            Text("No writing report yet. Check a field with at least 20 English words.")
                .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
        }
        Text("Local reports do not send text away. AI-style signals are a style estimate, not proof of authorship.")
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var overview: some View {
        ForEach(model.overviewScores.indices, id: \.self) { i in scoreRow(model.overviewScores[i]) }
        runButton(String(localized: "Check correctness with \(model.llmProvider)"), .correctness, sends: sendsLLM)
        if let r = model.insights[.readability], !r.highlights.isEmpty {
            section(String(localized: "Readability"))
            highlights(Array(r.highlights.prefix(20)))
        }
        Text(String(localized: "Local scores come from rules on this Mac and, when available, Apple's on-device model. \(model.llmProvider) checks run only when you press a button."))
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
    }

    @ViewBuilder private var tone: some View {
        HStack {
            Text("Target tone").font(.system(size: 12)).foregroundStyle(DS.text)
            Spacer()
            Picker("", selection: $settings.targetTone) {
                Text("None").tag(Tone?.none)
                ForEach(Tone.allCases, id: \.self) { Text($0.title).tag(Tone?.some($0)) }
            }
            .labelsHidden().frame(width: 150)
        }
        runButton(String(localized: "Detect tone"), .tone, sends: sendsLLM)
        if let t = model.insights[.toneDetect] {
            ForEach(t.labels.indices, id: \.self) { i in
                scoreRow(.init(id: "tone", name: t.labels[i].name, value: (t.labels[i].weight * 100).rounded()))
            }
            if !t.highlights.isEmpty {
                section(String(localized: "Sentences that stand out"))
                highlights(t.highlights)
            }
        }
    }

    @ViewBuilder private var originality: some View {
        Text(String(localized: "The AI rate blends style signals found on this Mac with \(model.llmProvider)'s judgement. Similarity compares the most distinctive sentences with titles and abstracts of academic papers."))
            .font(.system(size: 11)).foregroundStyle(DS.textSecondary).fixedSize(horizontal: false, vertical: true)
        runButton(String(localized: "Check originality"), .originality,
                  sends: String(localized: "\(model.llmProvider) reads the text and prepares searches; short queries go to OpenAlex and Crossref"))
        if let a = model.insights[.aiRate] {
            ForEach(a.scores.indices, id: \.self) { i in scoreRow(a.scores[i]) }
            ForEach(a.items.indices, id: \.self) { i in
                Text(a.items[i]).font(.system(size: 11)).foregroundStyle(DS.textSecondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let rewrites = model.findings.filter { $0.category == .aiStyle }
            if !rewrites.isEmpty {
                section(String(localized: "Sentences that read machine-written"))
                ForEach(rewrites.indices, id: \.self) { i in
                    let f = rewrites[i]
                    let tags = a.highlights.first { NSIntersectionRange($0.range, f.edit.range).length > 0 }?.note ?? ""
                    VStack(alignment: .leading, spacing: 4) {
                        Button { model.actions.highlight(f.edit.range) } label: {
                            Text(model.snippet(f.edit.range)).font(.system(size: 12)).foregroundStyle(DS.textSecondary)
                                .strikethrough().multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain).help(String(localized: "Show in the field"))
                        if !tags.isEmpty {
                            Text(Self.prettyPatternList(tags))
                                .font(.system(size: 10, weight: .medium)).foregroundStyle(DS.textTertiary)
                        }
                        Text(f.edit.replacement).font(.system(size: 12)).foregroundStyle(DS.text).textSelection(.enabled)
                        Button(String(localized: "Copy")) { model.actions.copy(f.edit.replacement) }.buttonStyle(.dsLink)
                    }
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
                }
            } else if !a.highlights.isEmpty {
                highlights(a.highlights.map { h in
                    Insight.Highlight(range: h.range, kind: h.kind, note: Self.prettyPatternList(h.note))
                })
            }
        } else if model.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 {
            let domain = WritingDomain.detect(bundleID: nil, text: model.text)
            let local = AIStyleSignals.analyse(model.text, domain: domain)
            let breakdown = AIStyleSignals.Kind.allCases
                .filter { (local.kindScores[$0] ?? 0) > 0 }
                .map { "\($0.title) \(local.kindScores[$0] ?? 0)" }
                .joined(separator: " · ")
            let detail = breakdown.isEmpty
                ? "\(AIJudgeCheck.bandTitle(for: local.score)) · " + String(localized: "On-device preview (no strong AI patterns)")
                : "\(AIJudgeCheck.bandTitle(for: local.score)) · \(breakdown)"
            scoreRow(Insight.Score(id: "ai-local-preview", name: String(localized: "On-device AI style"),
                                   value: Double(local.score), detail: detail, lowerIsBetter: true))
            Text(local.summary).font(.system(size: 11)).foregroundStyle(DS.textSecondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !local.flaggedSentences.isEmpty {
                section(String(localized: "Locally flagged sentences"))
                highlights(local.flaggedSentences.prefix(6).map { r in
                    let labels = local.patternIDs(in: r).map { AIStyleSignals.displayName(for: $0) }.joined(separator: " · ")
                    return Insight.Highlight(range: r, kind: "ai", note: labels)
                })
            }
        }
        if let s = model.insights[.similarity] {
            if let score = s.scores.first { scoreRow(score) }
            highlights(s.highlights)
            ForEach(s.items.indices, id: \.self) { i in
                Text(s.items[i]).font(.system(size: 10)).foregroundStyle(DS.textTertiary)
            }
        }
        Text("Estimates from writing style, not proof. Simple or non-native English is not treated as a sign of AI.")
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
    }

    /// Formats a comma-separated list of raw AI pattern IDs into human-readable labels.
    private static func prettyPatternList(_ raw: String) -> String {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { AIStyleSignals.displayName(for: $0) }
            .joined(separator: " · ")
    }

    @ViewBuilder private var citations: some View {
        HStack {
            Text("Style").font(.system(size: 12)).foregroundStyle(DS.text)
            Spacer()
            Picker("", selection: $settings.citationStyle) {
                Text("Automatic").tag(CitationStyle?.none)
                ForEach(CitationStyle.allCases, id: \.self) { Text($0.title).tag(CitationStyle?.some($0)) }
            }
            .labelsHidden().frame(width: 170)
            .onChange(of: settings.citationStyle) { _, _ in model.actions.run(.offline) }
        }
        if let c = model.insights[.citations] {
            if let s = c.scores.first { scoreRow(s) }
            if let l = c.labels.first { Text("Detected: \(l.name)").font(.system(size: 11)).foregroundStyle(DS.textSecondary) }
            highlights(c.highlights)
        } else {
            Text("No citations found in this text.").font(.system(size: 11)).foregroundStyle(DS.textSecondary)
        }
        let fixes = model.findings.filter { $0.category == .citation }
        if !fixes.isEmpty {
            Text("\(fixes.count) formatting fix(es) are underlined in the field with \(settings.hotkey.display).")
                .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
        }
        section(String(localized: "Find a source"))
        HStack {
            TextField(String(localized: "A claim or a title"), text: $model.citationQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.actions.findCitations(model.citationQuery) }
            Button("Search") { model.actions.findCitations(model.citationQuery) }.buttonStyle(.dsSecondary)
                .disabled(model.citationQuery.trimmingCharacters(in: .whitespaces).isEmpty || model.busy.contains(.citationsFind))
        }
        Label(String(localized: "\(model.llmProvider) prepares search queries; Crossref and OpenAlex return verified publication records"), systemImage: "globe")
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
        if model.busy.contains(.citationsFind) { DSSpinner() }
        if let e = model.errors[.citationsFind] { Text(e).font(.system(size: 11)).foregroundStyle(DS.catPunctuation) }
        ForEach(model.found.indices, id: \.self) { i in
            let r = model.found[i]
            let ref = CitationFormatter.reference(r, style: model.citationStyle)
            let cite = CitationFormatter.inText(r, style: model.citationStyle)
            VStack(alignment: .leading, spacing: 4) {
                Text(ref).font(.system(size: 11)).foregroundStyle(DS.text).textSelection(.enabled)
                HStack {
                    Button(String(localized: "Copy \(cite)")) { model.actions.copy(cite) }.buttonStyle(.dsLink)
                    Button(String(localized: "Copy reference")) { model.actions.copy(ref) }.buttonStyle(.dsLink)
                }
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
        }
    }

    @ViewBuilder private var reader: some View {
        HStack {
            Text("Audience").font(.system(size: 12)).foregroundStyle(DS.text)
            TextField(String(localized: "e.g. examiners, customers"), text: $settings.audience).textFieldStyle(.roundedBorder)
        }
        runButton(String(localized: "Predict reader reactions"), .reader, sends: sendsLLM)
        if let r = model.insights[.readerReactions] {
            ForEach(r.items.indices, id: \.self) { i in
                Text(r.items[i]).font(.system(size: 12)).foregroundStyle(DS.text).fixedSize(horizontal: false, vertical: true)
            }
            if !r.highlights.isEmpty {
                section(String(localized: "Where readers may get lost"))
                highlights(r.highlights)
            }
        }
        section(String(localized: "Grade against a rubric"))
        TextEditor(text: $settings.rubricText)
            .font(.system(size: 11))
            .scrollContentBackground(.hidden)
            .frame(height: 90)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(DS.group))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(DS.separator))
        runButton(String(localized: "Estimate grade"), .rubric, sends: sendsLLM)
        if let g = model.insights[.rubric] {
            ForEach(g.scores.indices, id: \.self) { i in scoreRow(g.scores[i]) }
            ForEach(g.items.indices, id: \.self) { i in
                Label(g.items[i], systemImage: "arrow.up.right").font(.system(size: 11)).foregroundStyle(DS.text)
            }
            Text("An estimate by a language model, not a mark.").font(.system(size: 10)).foregroundStyle(DS.textTertiary)
        }
    }

    @ViewBuilder private var rewrite: some View {
        Text(model.isSelection ? String(localized: "Paraphrases the selected text.")
                               : String(localized: "Select a sentence or paragraph first, then read the field again."))
            .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
        HStack {
            Text("Tone").font(.system(size: 12)).foregroundStyle(DS.text)
            Spacer()
            Picker("", selection: $model.paraphraseTone) {
                Text("Target tone").tag(Tone?.none)
                ForEach(Tone.allCases, id: \.self) { Text($0.title).tag(Tone?.some($0)) }
            }
            .labelsHidden().frame(width: 150)
        }
        runButton(String(localized: "Paraphrase"), .paraphrase, sends: sendsLLM)
        if let p = model.insights[.paraphrase] {
            ForEach(p.items.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.items[i]).font(.system(size: 12)).foregroundStyle(DS.text).textSelection(.enabled)
                    HStack {
                        Button(String(localized: "Replace")) { model.actions.applyParaphrase(p.items[i]) }.buttonStyle(.dsLinkStrong)
                        Button(String(localized: "Copy")) { model.actions.copy(p.items[i]) }.buttonStyle(.dsLink)
                    }
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
            }
        }
    }
}
