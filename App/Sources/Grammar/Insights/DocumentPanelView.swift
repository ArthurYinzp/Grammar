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
            DSSeparator()
            footer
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
                    .font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                Spacer()
                Button { model.actions.reread() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.dsGhost)
                    .help(String(localized: "Read the field again")).accessibilityLabel(String(localized: "Read the field again"))
            }
            .padding(.top, 26)
            ScrollViewReader { tabs in ScrollView(.horizontal, showsIndicators: false) {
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
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(2)
                .background(Capsule().fill(DS.control))
            }
            .onAppear { tabs.scrollTo(model.tab.id, anchor: .center) }
            .onChange(of: model.tab) { _, tab in withAnimation(DS.Motion.reduceMotion ? nil : .default) { tabs.scrollTo(tab.id, anchor: .center) } }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    /// Under every tab: where its text goes.
    private var footer: some View {
        DestinationLine(destination: model.destination, openModels: model.actions.openModels)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Shared parts

    func scoreRow(_ s: Insight.Score) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.name).font(DS.Font.small).foregroundStyle(DS.text)
                Spacer()
                Text("\(Int(s.value))").font(DS.Font.chip.monospacedDigit())
                    .foregroundStyle(DS.text)
            }
            DSMeter(value: s.value / 100)
            if !s.detail.isEmpty { note(s.detail) }
        }
        .explained(s.about)
    }

    func highlights(_ list: [Insight.Highlight]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(list.indices, id: \.self) { i in
                let h = list[i]
                Button { model.actions.highlight(h.range) } label: {
                    card {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.snippet(h.range)).font(DS.Font.body).foregroundStyle(DS.text)
                                .multilineTextAlignment(.leading)
                            if !h.note.isEmpty { note(h.note) }
                        }
                    }
                }
                .buttonStyle(.plain)
                .explained(String(localized: "Show in the field"))
            }
        }
    }

    func section(_ title: String) -> some View {
        Text(title).font(DS.Font.pill).foregroundStyle(DS.textSecondary).accessibilityAddTraits(.isHeader)
    }

    func note(_ s: String) -> some View {
        Text(s).font(DS.Font.caption).foregroundStyle(DS.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    /// One line of a result.
    func item(_ s: String) -> some View {
        Text(s).font(DS.Font.body).foregroundStyle(DS.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.group))
    }

    /// A setting of the tab: its label on the left, the control on the right.
    func option(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            Text(title).font(DS.Font.body).foregroundStyle(DS.text)
            Spacer()
            control().labelsHidden().frame(width: 170)
        }
    }

    func textBox(_ text: Binding<String>, label: String, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(DS.Font.body)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
            .accessibilityLabel(label)
    }

    /// Runs a job that sends the text to DeepSeek. Below it, while it runs or when it failed, its state.
    @ViewBuilder
    func runButton(_ title: String, _ job: DocumentModel.Job, working: String = String(localized: "Checking…")) -> some View {
        Button { model.actions.run(job) } label: { DSLabel(title, systemImage: "cloud") }
            .buttonStyle(.dsPrimary)
            .disabled(!model.hasDeepSeek || model.busy.contains(job))
        status([job], working: working)
    }

    @ViewBuilder
    func status(_ jobs: [DocumentModel.Job], working: String = String(localized: "Checking…")) -> some View {
        if jobs.contains(where: model.busy.contains) {
            StatusLine(kind: .working, text: working)
        } else if let e = jobs.lazy.compactMap({ model.errors[$0] }).first {
            StatusLine(kind: .error, text: e)
        }
    }
}
