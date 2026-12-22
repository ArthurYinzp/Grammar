import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var overview: some View {
        ForEach(model.overviewScores.indices, id: \.self) { i in scoreRow(model.overviewScores[i]) }
        runButton(String(localized: "Check correctness with \(model.llmProvider)"), .correctness, sends: sendsLLM)
        if let r = model.insights[.readability], !r.highlights.isEmpty {
            section(String(localized: "Readability"))
            highlights(Array(r.highlights.prefix(20)))
        }
        Text(String(localized: "Local scores come from rules on this Mac and, when available, Apple's on-device model. \(model.llmProvider) checks run only when you press a button."))
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
    }

    @ViewBuilder var reports: some View {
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

    @ViewBuilder var tone: some View {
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

    @ViewBuilder var citations: some View {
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

    @ViewBuilder var reader: some View {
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

    @ViewBuilder var rewrite: some View {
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
