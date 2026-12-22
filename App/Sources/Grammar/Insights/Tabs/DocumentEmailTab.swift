import GrammarChecks
import GrammarCore
import SwiftUI

extension DocumentPanelView {
    @ViewBuilder var email: some View {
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
}
