import GrammarChecks
import GrammarCore
import SwiftUI

/// Shell of the document panel (⌃⌥D): header, animated tab bar, and shared building blocks.
/// Individual tab bodies live under `Insights/Tabs/`:
/// - `DocumentEmailTab.swift`
/// - `DocumentOriginalityTab.swift`
/// - `DocumentSecondaryTabs.swift` (Overview, Reports, Tone, Citations, Reader & Grade, Rewrite)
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
        .onChange(of: model.tab) { _, _ in model.actions.syncAIHighlights() }
        .onChange(of: model.highlightAIInEditor) { _, _ in model.actions.syncAIHighlights() }
        .onChange(of: model.aiHighlightHighOnly) { _, _ in model.actions.syncAIHighlights() }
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

    // MARK: Shared parts

    func scoreRow(_ s: Insight.Score) -> some View {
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

    func highlights(_ list: [Insight.Highlight]) -> some View {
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

    func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.textSecondary).textCase(.uppercase)
    }

    @ViewBuilder
    func runButton(_ title: String, _ job: DocumentModel.Job, sends: String?) -> some View {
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

    var sendsLLM: String { String(localized: "Sends the text to \(model.llmProvider) (\(model.llmName))") }
}
