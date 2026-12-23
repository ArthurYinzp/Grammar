import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var originality: some View {
        Text(String(localized: "The AI rate combines \(model.llmProvider) (\(model.llmName)) with style signals found on this Mac. Apple Intelligence is only used for basic spelling and grammar."))
            .font(.system(size: 11)).foregroundStyle(DS.textSecondary).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Button(String(localized: "Check AI rate")) { model.actions.run(.aiRate) }
                .buttonStyle(.dsPrimary)
                .disabled(model.busy.contains(.aiRate) || model.busy.contains(.originality))
            Button(String(localized: "Check similarity")) { model.actions.run(.originality) }
                .buttonStyle(.dsSecondary)
                .disabled(model.busy.contains(.aiRate) || model.busy.contains(.originality))
            if model.busy.contains(.aiRate) || model.busy.contains(.originality) { DSSpinner() }
        }
        if model.hasDeepSeek {
            Label(sendsLLM, systemImage: "cloud").font(.system(size: 10)).foregroundStyle(DS.textTertiary)
        } else {
            Text("Add a DeepSeek key in Settings › Models to run LLM AI-rate detection.")
                .font(.system(size: 11)).foregroundStyle(DS.catPunctuation).fixedSize(horizontal: false, vertical: true)
        }
        if let e = model.errors[.aiRate] ?? model.errors[.originality] {
            Text(e).font(.system(size: 11)).foregroundStyle(DS.catPunctuation).fixedSize(horizontal: false, vertical: true)
        }

        if let a = model.insights[.aiRate] {
            ForEach(a.scores.indices, id: \.self) { i in scoreRow(a.scores[i]) }
            ForEach(a.items.indices, id: \.self) { i in
                Text(a.items[i]).font(.system(size: 11)).foregroundStyle(DS.textSecondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if model.busy.contains(.aiRate) || model.busy.contains(.originality) {
            HStack(spacing: 8) {
                DSSpinner()
                Text(String(localized: "Analyzing AI rate with \(model.llmProvider)…"))
                    .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
        } else if model.hasDeepSeek, !AIRateScale.isLongEnough(model.text) {
            Text(AIRateScale.tooShort)
                .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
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
                section(String(localized: "Flagged sentences & rewrites"))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(displayed) { item in
                        aiRiskSentenceCard(item)
                    }
                }
            } else {
                Text("No high-risk sentences match the current filter.")
                    .font(.system(size: 11)).foregroundStyle(DS.textSecondary)
            }
        }

        if let s = model.insights[.similarity] {
            if let score = s.scores.first { scoreRow(score) }
            highlights(s.highlights)
            ForEach(s.items.indices, id: \.self) { i in
                Text(s.items[i]).font(.system(size: 10)).foregroundStyle(DS.textTertiary)
            }
        }
        Text("Estimates from writing style, not proof. Lightly AI-edited text usually can't be told apart from human writing. Simple or non-native English is not treated as a sign of AI.")
            .font(.system(size: 10)).foregroundStyle(DS.textTertiary)
    }

    private func aiRiskControlsBar(highCount: Int, medCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if highCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(DS.aiHigh).frame(width: 7, height: 7)
                        Text(String(localized: "\(highCount) high-risk"))
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.text)
                    }
                }
                if medCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(DS.aiMedium).frame(width: 7, height: 7)
                        Text(String(localized: "\(medCount) medium-risk"))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(DS.textSecondary)
                    }
                }
                Spacer()
                if highCount > 0 && medCount > 0 {
                    Button {
                        model.aiHighlightHighOnly.toggle()
                    } label: {
                        Text(model.aiHighlightHighOnly ? String(localized: "High only") : String(localized: "All risky"))
                            .font(.system(size: 10, weight: .semibold))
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
                    Label(model.highlightAIInEditor
                          ? String(localized: "Highlighting in editor")
                          : String(localized: "Highlight in editor"),
                          systemImage: "highlighter")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.ds(model.highlightAIInEditor ? .secondary : .ghost, small: true))
                Spacer()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
    }

    private func aiAnnotatedTextCard(_ sentences: [DocumentModel.AIRiskSentence]) -> some View {
        let attributed = Self.buildAnnotatedText(model.text, sentences: sentences)
        return ScrollView {
            Text(attributed)
                .font(.system(size: 12))
                .lineSpacing(4)
                .foregroundStyle(DS.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(maxHeight: 200)
        .background(RoundedRectangle(cornerRadius: 8).fill(DS.field))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(DS.separator, lineWidth: 0.5))
    }

    private func aiRiskSentenceCard(_ item: DocumentModel.AIRiskSentence) -> some View {
        let isHigh = item.level == .high
        let badgeColor = isHigh ? DS.aiHigh : DS.aiMedium
        let fillColor = isHigh ? DS.aiHighFill : DS.aiMediumFill
        let borderColor = isHigh ? DS.aiHighBorder : DS.aiMediumBorder
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(item.level.title) · \(item.score)%")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(fillColor))
                    .foregroundStyle(badgeColor)
                Spacer()
                Button {
                    model.actions.highlightRisk(item.range, item.level)
                } label: {
                    Label(String(localized: "Locate"), systemImage: "scope")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.textSecondary)
                .help(String(localized: "Highlight this sentence in the editor"))
            }

            Button { model.actions.highlightRisk(item.range, item.level) } label: {
                Text(model.snippet(item.range))
                    .font(.system(size: 12))
                    .foregroundStyle(item.rewrite != nil ? DS.textSecondary : DS.text)
                    .strikethrough(item.rewrite != nil)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(fillColor))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Show in the field"))

            if !item.patternIDs.isEmpty {
                Text(item.patternIDs.map { AIStyleSignals.displayName(for: $0) }.joined(separator: " · "))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.textTertiary)
            }

            if let rewrite = item.rewrite, !rewrite.isEmpty {
                Text(rewrite)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "Copy rewrite")) { model.actions.copy(rewrite) }
                    .buttonStyle(.dsLink)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(DS.group))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: isHigh ? 1.0 : 0.6))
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
