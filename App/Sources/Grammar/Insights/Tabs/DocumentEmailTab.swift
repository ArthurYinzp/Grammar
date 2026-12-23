import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var email: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                section(String(localized: "Replying to"))
                Spacer()
                if !model.emailContextText.isEmpty {
                    Button("Clear") { model.emailContextText = "" }.buttonStyle(.dsLink)
                }
            }
            textBox($model.emailContextText, label: String(localized: "Replying to"), height: 80)
        }
        option(String(localized: "Goal")) {
            Picker("Goal", selection: $model.emailIntent) {
                ForEach(EmailIntent.allCases) { Text($0.title).tag($0) }
            }
        }
        option(String(localized: "Tone")) {
            Picker("Tone", selection: $model.emailTone) {
                ForEach([Tone.neutral, .formal, .friendly, .direct, .empathetic], id: \.self) { Text($0.title).tag($0) }
            }
        }
        runButton(emailHasContext ? String(localized: "Write a reply") : String(localized: "Improve the draft"),
                  .emailCompose, working: String(localized: "Writing…"))

        if !model.emailTips.isEmpty {
            section(String(localized: "Tips"))
            ForEach(model.emailTips.indices, id: \.self) { item(model.emailTips[$0]) }
        }
        if !model.emailDrafts.isEmpty {
            section(String(localized: "Drafts"))
            ForEach(model.emailDrafts) { draft in
                version(draft.body, title: draft.label, subject: draft.subject)
            }
        }

        DSSeparator().padding(.vertical, 4)

        if let e = model.insights[.email] {
            section(String(localized: "Report"))
            ForEach(e.scores.indices, id: \.self) { i in scoreRow(e.scores[i]) }
            if !e.items.isEmpty {
                section(String(localized: "Suggestions"))
                ForEach(e.items.indices, id: \.self) { item(e.items[$0]) }
            }
            if !e.highlights.isEmpty {
                section(String(localized: "Sentences to review"))
                highlights(e.highlights)
            }
        } else {
            StatusLine(kind: .empty, text: String(localized: "No email found"))
        }
    }

    /// Text the model wrote, to copy or to put into the field: drafts and paraphrases.
    func version(_ text: String, title: String? = nil, subject: String? = nil) -> some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                if let title { Text(title).font(DS.Font.bodySemibold).foregroundStyle(DS.text) }
                if let subject, !subject.isEmpty { note(String(localized: "Subject: \(subject)")).textSelection(.enabled) }
                item(text)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Copy") { model.actions.copy(text) }.buttonStyle(.ds(.secondary, small: true))
                    Button("Replace") { model.actions.applyParaphrase(text) }.buttonStyle(.ds(.primary, small: true))
                }
            }
        }
    }

    private var emailHasContext: Bool {
        !model.emailContextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
