import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var originality: some View {
        let longEnough = AIRateScale.isLongEnough(model.text)
        HStack(spacing: 8) {
            Button { model.actions.run(.aiRate) } label: { DSLabel("Check AI rate", systemImage: "cloud") }
                .buttonStyle(.dsPrimary)
                .disabled(!longEnough)
            Button { model.actions.run(.originality) } label: { DSLabel("Check similarity", systemImage: "cloud") }
                .buttonStyle(.dsSecondary)
        }
        .disabled(!model.hasDeepSeek || model.busy.contains(.aiRate) || model.busy.contains(.originality))
        status([.aiRate, .originality])

        if let a = model.insights[.aiRate] {
            ForEach(a.scores.indices, id: \.self) { i in scoreRow(a.scores[i]) }
            ForEach(a.items.indices, id: \.self) { item(a.items[$0]) }
        } else if model.hasDeepSeek, !longEnough {
            StatusLine(kind: .empty, text: AIRateScale.tooShort)
        }

        let allRisky = model.aiRiskSentences
        if !allRisky.isEmpty {
            let highCount = allRisky.filter { $0.level == .high }.count
            let medCount = allRisky.filter { $0.level == .medium }.count
            let displayed = model.visibleAIRiskSentences

            aiRiskControlsBar(highCount: highCount, medCount: medCount)

            section(String(localized: "Highlighted text"))
            aiAnnotatedTextCard(displayed)

            if !displayed.isEmpty {
                section(String(localized: "Sentences to review"))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(displayed) { item in
                        aiRiskSentenceCard(item)
                    }
                }
            } else {
                StatusLine(kind: .empty, text: String(localized: "No high-risk sentences"))
            }
        }

        if let s = model.insights[.similarity] {
            if let score = s.scores.first {
                scoreRow(score)
            } else {
                StatusLine(kind: .empty, text: String(localized: "Similarity: nothing to compare with"))
            }
            highlights(s.highlights)
            ForEach(s.items.indices, id: \.self) { i in
                note(s.items[i])
            }
        }
    }

    private func aiRiskControlsBar(highCount: Int, medCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if highCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(DS.aiHigh).frame(width: 7, height: 7)
                        Text(String(localized: "\(highCount) high-risk"))
                            .font(DS.Font.pill).foregroundStyle(DS.text)
                    }
                }
                if medCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(DS.aiMedium).frame(width: 7, height: 7)
                        Text(String(localized: "\(medCount) medium-risk"))
                            .font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                    }
                }
                Spacer()
                if highCount > 0 && medCount > 0 {
                    Button {
                        model.aiHighlightHighOnly.toggle()
                    } label: {
                        Text(model.aiHighlightHighOnly ? String(localized: "High only") : String(localized: "All risky"))
                            .font(DS.Font.pill)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(model.aiHighlightHighOnly ? DS.aiHighFill : DS.control))
                            .overlay(Capsule().stroke(model.aiHighlightHighOnly ? DS.aiHighBorder : DS.separator, lineWidth: 0.5))
                            .foregroundStyle(model.aiHighlightHighOnly ? DS.aiHigh : DS.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.highlightAIInEditor.toggle()
                } label: {
                    Label("Highlight in the field", systemImage: model.highlightAIInEditor ? "checkmark" : "highlighter")
                        .font(DS.Font.caption)
                }
                .buttonStyle(.ds(model.highlightAIInEditor ? .secondary : .ghost, small: true))
                Spacer()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: DS.Radius.field).fill(DS.group))
    }

    private func aiAnnotatedTextCard(_ sentences: [DocumentModel.AIRiskSentence]) -> some View {
        let attributed = Self.buildAnnotatedText(model.text, sentences: sentences)
        return ScrollView {
            Text(attributed)
                .font(DS.Font.body)
                .lineSpacing(4)
                .foregroundStyle(DS.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(maxHeight: 200)
        .background(RoundedRectangle(cornerRadius: DS.Radius.field).fill(DS.field))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.field).stroke(DS.separator, lineWidth: 0.5))
    }

    private func aiRiskSentenceCard(_ item: DocumentModel.AIRiskSentence) -> some View {
        let isHigh = item.level == .high
        let badgeColor = isHigh ? DS.aiHigh : DS.aiMedium
        let fillColor = isHigh ? DS.aiHighFill : DS.aiMediumFill
        let borderColor = isHigh ? DS.aiHighBorder : DS.aiMediumBorder
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(item.level.title) · \(item.score)%")
                    .font(DS.Font.pill.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(fillColor))
                    .foregroundStyle(badgeColor)
                Spacer()
                Button {
                    model.actions.highlightRisk(item.range, item.level)
                } label: {
                    Label(String(localized: "Locate"), systemImage: "scope")
                        .font(DS.Font.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.textSecondary)
            }

            Button { model.actions.highlightRisk(item.range, item.level) } label: {
                Text(model.snippet(item.range))
                    .font(DS.Font.body)
                    .foregroundStyle(item.rewrite != nil ? DS.textSecondary : DS.text)
                    .strikethrough(item.rewrite != nil)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(fillColor))
            }
            .buttonStyle(.plain)
            .explained(String(localized: "Show in the field"))

            if !item.patternIDs.isEmpty {
                Text(item.patternIDs.map { AIStyleSignals.displayName(for: $0) }.joined(separator: " · "))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.textSecondary)
            }

            if let rewrite = item.rewrite, !rewrite.isEmpty {
                Text(rewrite)
                    .font(DS.Font.body)
                    .foregroundStyle(DS.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "Copy rewrite")) { model.actions.copy(rewrite) }
                    .buttonStyle(.dsLink)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: DS.Radius.field).fill(DS.group))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.field).stroke(borderColor, lineWidth: isHigh ? 1.0 : 0.6))
    }

    /// Builds an inline highlighted `AttributedString` of `text` with High-risk (coral) and Medium-risk (amber)
    /// sentence shading so users can inspect flagged sentences right inside their full prose context.
    private static func buildAnnotatedText(_ text: String, sentences: [DocumentModel.AIRiskSentence]) -> AttributedString {
        var result = AttributedString(text)
        let ns = text as NSString
        for s in sentences {
            guard s.range.location >= 0, NSMaxRange(s.range) <= ns.length,
                  let swiftRange = Range(s.range, in: text),
                  let start = AttributedString.Index(swiftRange.lowerBound, within: result),
                  let end = AttributedString.Index(swiftRange.upperBound, within: result),
                  start < end else { continue }
            let isHigh = s.level == .high
            result[start..<end].backgroundColor = isHigh ? DS.aiHighFill : DS.aiMediumFill
            result[start..<end].underlineStyle = isHigh
                ? Text.LineStyle(pattern: .solid, color: DS.aiHighBorder)
                : Text.LineStyle(pattern: .dot, color: DS.aiMediumBorder)
        }
        return result
    }
}
