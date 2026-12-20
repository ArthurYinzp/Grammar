import GrammarChecks
import GrammarCore
import SwiftUI

/// What the chosen action answered: scores, tones and notes to read, and the new versions as a diff with Replace.
struct ParagraphResultCard: View {
    struct Actions {
        var back: () -> Void = {}
        var retry: () -> Void = {}
        var version: (Int) -> Void = { _ in }
        var copy: () -> Void = {}
        var replace: () -> Void = {}
    }

    let title: String
    let symbol: String
    let original: String
    let face: ParagraphActionsController.Face
    var note: String?
    var canReplace = true
    var provider: String = "DeepSeek"
    let model: String
    var actions = Actions()

    /// Longer results scroll.
    private static let maxPlain = 900

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch face {
            case .menu: EmptyView()
            case .running:
                HStack(spacing: 8) {
                    DSSpinner()
                    Text(String(localized: "Asking \(provider)…")).font(DS.Font.body).foregroundStyle(DS.textSecondary)
                }
            case .failed(let why):
                text(why)
                Button { actions.retry() } label: { DSLabel("Try again") }.buttonStyle(.dsSecondary)
            case .result(let r, let i):
                if length(r, i) > Self.maxPlain {
                    ScrollView { details(r, i).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 340)
                } else {
                    details(r, i)
                }
                if let note { text(note, symbol: "exclamationmark.triangle") }
                if r.versions.indices.contains(i) { buttons }
            }
            DSSeparator()
            PrivacyLine(text: "\(provider) · \(model)", symbol: "cloud")
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
        .frame(width: 440, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: actions.back) { Image(systemName: "chevron.left").fontWeight(.semibold) }
                .buttonStyle(.dsLink)
                .accessibilityLabel("Back to the list")
            Image(systemName: symbol).foregroundStyle(DS.brand).accessibilityHidden(true)
            Text(title).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
            Spacer(minLength: 0)
            if case .result(let r, let i) = face, r.versions.count > 1 {
                DSSegmented(selection: Binding(get: { i }, set: { actions.version($0) }),
                            options: r.versions.indices.map { (value: $0, label: "\($0 + 1)") })
                    .accessibilityLabel("Version")
            }
        }
    }

    private func length(_ r: ParagraphActionResult, _ i: Int) -> Int {
        var n = r.versions.indices.contains(i) ? original.count + r.versions[i].count : 0
        if let s = r.insight {
            n += s.items.reduce(0) { $0 + $1.count }
            let ns = original as NSString
            if r.versions.isEmpty { n += s.highlights.reduce(0) { $0 + $1.note.count + ns.substring(with: $1.range).count } }
        }
        return n
    }

    @ViewBuilder private func details(_ r: ParagraphActionResult, _ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = r.insight { insight(s, quotes: r.versions.isEmpty) }
            if r.versions.indices.contains(i) {
                if r.insight != nil { heading(String(localized: "In plainer words")) }
                Self.diff(from: original, to: r.versions[i])
                    .font(DS.Font.body)
                    .lineSpacing(DS.bodyLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func insight(_ s: Insight, quotes: Bool) -> some View {
        if let score = s.scores.first {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(Int(score.value.rounded()))%").font(.system(size: 24, weight: .semibold)).foregroundStyle(DS.text)
                Text(score.detail).font(DS.Font.small).foregroundStyle(DS.textSecondary)
            }
            DSMeter(value: score.value / 100)
        }
        ForEach(s.labels.indices, id: \.self) { i in
            HStack(spacing: 10) {
                Text(s.labels[i].name).font(DS.Font.bodyMedium).foregroundStyle(DS.text).frame(width: 90, alignment: .leading)
                DSMeter(value: s.labels[i].weight)
            }
        }
        ForEach(s.items.indices, id: \.self) { text(s.items[$0]) }
        if quotes {
            ForEach(s.highlights.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 2) {
                    Text("“\((original as NSString).substring(with: s.highlights[i].range))”").font(DS.Font.body).foregroundStyle(DS.text)
                    if !s.highlights[i].note.isEmpty {
                        Text(s.highlights[i].note).font(DS.Font.small).foregroundStyle(DS.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(action: actions.copy) { DSLabel("Copy") }.buttonStyle(.dsGhost)
            Button(action: actions.retry) { DSLabel("Try again") }.buttonStyle(.dsGhost)
            Spacer(minLength: 0)
            Button(action: actions.replace) { DSLabel("Replace", kbd: "⏎") }.buttonStyle(.dsPrimary)
                .dsKeyLabel("Replace", kbd: "⏎")
                .disabled(!canReplace)
        }
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(DS.Font.pill).foregroundStyle(DS.textSecondary)
    }

    private func text(_ s: String, symbol: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).font(DS.Font.small).accessibilityHidden(true) }
            Text(s).font(DS.Font.body).lineSpacing(DS.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(DS.textSecondary)
    }

    /// The new text with what it adds in color and what it drops struck through.
    static func diff(from old: String, to new: String) -> Text {
        var afterRemoved = false
        return Diff.segments(original: old, edits: Diff.edits(from: old, to: new)).reduce(Text(verbatim: "")) { out, s in
            // A little room between a dropped word and the one that takes its place.
            let gap = Text(verbatim: afterRemoved ? "\u{2009}" : "")
            afterRemoved = false
            switch s {
            case .same(let t): return out + Text(verbatim: t).foregroundColor(DS.text)
            case .removed(let t):
                afterRemoved = true
                return out + Text(verbatim: t).foregroundColor(DS.textSecondary).strikethrough(true, color: DS.catSpelling)
            case .added(let t): return out + gap + Text(verbatim: t).foregroundColor(DS.catRewrite).fontWeight(.medium)
            }
        }
    }
}
