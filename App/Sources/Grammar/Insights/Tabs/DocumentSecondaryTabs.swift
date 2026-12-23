import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var overview: some View {
        ForEach(model.overviewScores.indices, id: \.self) { i in scoreRow(model.overviewScores[i]) }
        runButton(String(localized: "Check with \(model.llmProvider)"), .correctness)
        if let r = model.insights[.readability], !r.highlights.isEmpty {
            section(String(localized: "Readability"))
            highlights(Array(r.highlights.prefix(20)))
        }
    }

    @ViewBuilder var reports: some View {
        if let r = model.insights[.writingReports] {
            ForEach(r.scores.indices, id: \.self) { i in scoreRow(r.scores[i]) }
            if !r.items.isEmpty {
                section(String(localized: "Summary"))
                ForEach(r.items.indices, id: \.self) { item(r.items[$0]) }
            }
            if !r.highlights.isEmpty {
                section(String(localized: "Sentences to review"))
                highlights(r.highlights)
            }
        } else {
            StatusLine(kind: .empty, text: String(localized: "Needs at least 20 English words"))
        }
    }

    @ViewBuilder var tone: some View {
        option(String(localized: "Target tone")) { tonePicker($settings.targetTone) }
        runButton(String(localized: "Check tone"), .tone)
        if let t = model.insights[.toneDetect] {
            ForEach(t.labels.indices, id: \.self) { i in
                scoreRow(.init(id: "tone", name: t.labels[i].name, value: (t.labels[i].weight * 100).rounded()))
            }
            if !t.highlights.isEmpty {
                section(String(localized: "Sentences to review"))
                highlights(t.highlights)
            }
        }
    }

    @ViewBuilder var citations: some View {
        option(String(localized: "Referencing style")) {
            Picker("", selection: $settings.citationStyle) {
                Text("Automatic").tag(CitationStyle?.none)
                ForEach(CitationStyle.allCases, id: \.self) { Text($0.title).tag(CitationStyle?.some($0)) }
            }
            .accessibilityLabel("Referencing style")
            .onChange(of: settings.citationStyle) { _, _ in model.actions.run(.offline) }
        }
        if let c = model.insights[.citations] {
            if let s = c.scores.first { scoreRow(s) }
            if let l = c.labels.first { note(String(localized: "Detected: \(l.name)")) }
            highlights(c.highlights)
        } else {
            StatusLine(kind: .empty, text: String(localized: "No citations found"))
        }
        let fixes = model.findings.filter { $0.category == .citation }.count
        if fixes > 0 {
            note(fixes == 1 ? String(localized: "\(fixes) formatting mistake") : String(localized: "\(fixes) formatting mistakes"))
        }
        section(String(localized: "Find a source"))
        TextField(String(localized: "Claim or title"), text: $model.citationQuery)
            .textFieldStyle(.roundedBorder)
            .onSubmit { model.actions.findCitations(model.citationQuery) }
        Button { model.actions.findCitations(model.citationQuery) } label: { DSLabel("Search", systemImage: "cloud") }
            .buttonStyle(.dsPrimary)
            .disabled(!model.hasDeepSeek || model.citationQuery.trimmingCharacters(in: .whitespaces).isEmpty
                || model.busy.contains(.citationsFind))
        status([.citationsFind], working: String(localized: "Searching…"))
        ForEach(model.found.indices, id: \.self) { i in
            let r = model.found[i]
            let ref = CitationFormatter.reference(r, style: model.citationStyle)
            let cite = CitationFormatter.inText(r, style: model.citationStyle)
            card {
                VStack(alignment: .leading, spacing: 6) {
                    item(ref)
                    HStack(spacing: 8) {
                        Spacer()
                        Button(String(localized: "Copy \(cite)")) { model.actions.copy(cite) }.buttonStyle(.ds(.secondary, small: true))
                        Button(String(localized: "Copy reference")) { model.actions.copy(ref) }.buttonStyle(.ds(.secondary, small: true))
                    }
                }
            }
        }
    }

    @ViewBuilder var reader: some View {
        option(String(localized: "Audience")) {
            TextField(String(localized: "Examiners"), text: $settings.audience).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Audience")
        }
        runButton(String(localized: "Check reactions"), .reader)
        if let r = model.insights[.readerReactions] {
            ForEach(r.items.indices, id: \.self) { item(r.items[$0]) }
            if !r.highlights.isEmpty {
                section(String(localized: "Sentences to review"))
                highlights(r.highlights)
            }
        }
        DSSeparator().padding(.vertical, 4)
        section(String(localized: "Rubric"))
        textBox($settings.rubricText, label: String(localized: "Rubric"), height: 90)
        runButton(String(localized: "Estimate grade"), .rubric)
            .disabled(settings.rubricText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if let g = model.insights[.rubric] {
            section(String(localized: "Estimated grade"))
            ForEach(g.scores.indices, id: \.self) { i in scoreRow(g.scores[i]) }
            ForEach(g.items.indices, id: \.self) { item(g.items[$0]) }
        }
    }

    @ViewBuilder var rewrite: some View {
        option(String(localized: "Tone")) { tonePicker($model.paraphraseTone) }
        runButton(model.isSelection ? String(localized: "Rewrite selection") : String(localized: "Rewrite text"), .paraphrase,
                  working: String(localized: "Rewriting…"))
        if let p = model.insights[.paraphrase] {
            ForEach(p.items.indices, id: \.self) { version(p.items[$0]) }
        }
    }

    private func tonePicker(_ tone: Binding<Tone?>) -> some View {
        Picker("", selection: tone) {
            Text("None").tag(Tone?.none)
            ForEach(Tone.allCases, id: \.self) { Text($0.title).tag(Tone?.some($0)) }
        }
        .accessibilityLabel("Tone")
    }
}
