import GrammarChecks
import GrammarCore
import SwiftUI

/// Settings › Writing (design_code.md §8.2). Grammar checks English only; text the detector is sure is another
/// language is skipped. English variant picks the prompt's variant line. Check for, Casual mode, Oxford comma and
/// Protect are post-filters in Core (`CheckOptions`, `EditFilter`, stage 9, eval in PLAN.md §2). Each check reads
/// them, so a change applies to the next check. Explain each fix is UI-only.
struct WritingPane: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Spelling and grammar", first: true)
            SettingsGroup {
                SettingsRow("English variant") {
                    DSSegmented(selection: $settings.englishVariant,
                                options: EnglishVariant.allCases.map { ($0, $0.rawValue) })
                }
                SettingsDivider()
                SettingsRow("Check for") {
                    DSSegmented(selection: $settings.checkLevel,
                                options: CheckLevel.allCases.map { ($0, $0.title) })
                }
                SettingsDivider()
                SettingsRow("Improve") {
                    SettingsSwitch(isOn: $settings.improve, label: "Improve")
                }
            }

            SettingsGroupHeader("Rewrites and suggestions")
            SettingsGroup {
                SettingsRow(leading: {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsLabel(title: "My English level")
                        Text(settings.englishLevel?.detail
                            ?? String(localized: "Rewrites and wording suggestions can stay within your own vocabulary and grammar."))
                            .font(DS.Font.caption).foregroundStyle(DS.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }, control: {
                    Picker("My English level", selection: $settings.englishLevel) {
                        Text("Not set").tag(EnglishLevel?.none)
                        ForEach(EnglishLevel.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(EnglishLevel?.some($0)) }
                    }
                    .labelsHidden().frame(width: 110)
                })
            }

            SettingsGroupHeader("Style")
            SettingsGroup {
                SettingsRow("Casual mode in chat apps") {
                    SettingsSwitch(isOn: $settings.casualMode, label: "Casual mode in chat apps")
                }
                SettingsDivider()
                SettingsRow("Oxford comma") {
                    SettingsSwitch(isOn: $settings.oxfordComma, label: "Oxford comma")
                }
                SettingsDivider()
                SettingsRow("Protect names, code and links") {
                    SettingsSwitch(isOn: $settings.protectTokens, label: "Protect names, code and links")
                }
                SettingsDivider()
                SettingsRow("Explain each fix") {
                    SettingsSwitch(isOn: $settings.explainFixes, label: "Explain each fix")
                }
            }

            if settings.improve {
                ChecksGroup(settings: settings)
            }

            SettingsGroupHeader("Personal dictionary")
            TextBox(text: $settings.dictionaryText, placeholder: "Grammar\nKubernetes")

            SettingsGroupHeader("Snippets")
            TextBox(text: $settings.snippetsText, placeholder: ";sig = Best wishes,\\nAlex")

            SuppressionsGroup(settings: settings)
        }
    }
}

/// Settings › Writing › Muted & ignored: view and restore muted rules, per-app muted categories, and
/// hashed ignored instances (no plaintext user prose is stored).
private struct SuppressionsGroup: View {
    @ObservedObject var settings: AppSettings

    private var sortedRules: [String] { settings.suppressions.mutedRules.sorted() }
    private var sortedAppCategories: [(bundleID: String, category: FixCategory)] {
        settings.suppressions.mutedCategoriesByApp.keys.sorted().flatMap { bundleID in
            settings.suppressions.mutedCategories(in: bundleID)
                .sorted { $0.title < $1.title }
                .map { (bundleID, $0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Muted & ignored")
            SettingsGroup {
                if settings.suppressions.isEmpty {
                    SettingsRow("No muted rules or ignored items") { EmptyView() }
                } else {
                    if settings.suppressions.ignoredCount > 0 {
                        SettingsRow("Ignored suggestions (\(settings.suppressions.ignoredCount))") {
                            Button("Clear") {
                                var store = settings.suppressions
                                store.clearIgnoredInstances()
                                settings.suppressions = store
                            }
                            .buttonStyle(.ds(.secondary, small: true))
                        }
                    }
                    ForEach(Array(sortedRules.enumerated()), id: \.element) { idx, ruleID in
                        if idx > 0 || settings.suppressions.ignoredCount > 0 { SettingsDivider() }
                        SettingsRow(leading: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ruleID).font(DS.Font.body).foregroundStyle(DS.text)
                                Text("Muted rule").font(DS.Font.caption).foregroundStyle(DS.textTertiary)
                            }
                        }, control: {
                            Button("Restore") {
                                var store = settings.suppressions
                                store.unmuteRule(ruleID)
                                settings.suppressions = store
                            }
                            .buttonStyle(.ds(.secondary, small: true))
                        })
                    }
                    ForEach(Array(sortedAppCategories.enumerated()), id: \.offset) { idx, item in
                        if idx > 0 || !sortedRules.isEmpty || settings.suppressions.ignoredCount > 0 {
                            SettingsDivider()
                        }
                        let appName = settings.checkedApps[item.bundleID] ?? item.bundleID
                        SettingsRow(leading: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.category.title) in \(appName)").font(DS.Font.body).foregroundStyle(DS.text)
                                Text("Muted category").font(DS.Font.caption).foregroundStyle(DS.textTertiary)
                            }
                        }, control: {
                            Button("Restore") {
                                var store = settings.suppressions
                                store.unmuteCategory(item.category, in: item.bundleID)
                                settings.suppressions = store
                            }
                            .buttonStyle(.ds(.secondary, small: true))
                        })
                    }
                }
            }
        }
    }
}

/// Settings › Writing › Checks: a switch per check of `GrammarChecks`, the brand tone, the referencing style, and the
/// user's style guide, personal dictionary and snippets. Checks that send text say where.
private struct ChecksGroup: View {
    @ObservedObject var settings: AppSettings

    private func toggle(_ id: CheckID) -> Binding<Bool> {
        Binding(get: { settings.isCheckOn(id) }, set: { settings.setCheck(id, on: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Checks")
            SettingsGroup {
                SettingsRow("Email report") {
                    SettingsSwitch(isOn: toggle(.email), label: "Email report")
                }
                SettingsDivider()
                SettingsRow("Writing reports") {
                    SettingsSwitch(isOn: toggle(.writingReports), label: "Writing reports")
                }
                SettingsDivider()
                SettingsRow("Readability") {
                    SettingsSwitch(isOn: toggle(.readability), label: "Readability")
                }
                SettingsDivider()
                SettingsRow("Citations") {
                    SettingsSwitch(isOn: toggle(.citations), label: "Citations")
                }
                SettingsDivider()
                SettingsRow("Style guide") {
                    SettingsSwitch(isOn: toggle(.styleGuide), label: "Style guide")
                }
                SettingsDivider()
                SettingsRow("Clarity and long sentences") {
                    SettingsSwitch(isOn: toggle(.clarity), label: "Clarity and long sentences")
                }
                SettingsDivider()
                SettingsRow("Academic style") {
                    SettingsSwitch(isOn: toggle(.academic), label: "Academic style")
                }
                SettingsDivider()
                SettingsRow("Fluency") {
                    SettingsSwitch(isOn: toggle(.fluency), label: "Fluency")
                }
                SettingsDivider()
                SettingsRow("Tone") {
                    SettingsSwitch(isOn: toggle(.tone), label: "Tone")
                }
                SettingsDivider()
                SettingsRow("Underline AI-style wording") {
                    SettingsSwitch(isOn: toggle(.aiStyle), label: "Underline AI-style wording")
                }
                SettingsDivider()
                SettingsRow("Brand tone") {
                    Picker("", selection: $settings.targetTone) {
                        Text("None").tag(Tone?.none)
                        ForEach(Tone.allCases, id: \.self) { Text($0.title).tag(Tone?.some($0)) }
                    }
                    .labelsHidden().frame(width: 160)
                }
                SettingsDivider()
                SettingsRow("Referencing style") {
                    Picker("", selection: $settings.citationStyle) {
                        Text("Automatic").tag(CitationStyle?.none)
                        ForEach(CitationStyle.allCases, id: \.self) { Text($0.title).tag(CitationStyle?.some($0)) }
                    }
                    .labelsHidden().frame(width: 180)
                }
            }
            SettingsGroupHeader("Style guide")
            TextBox(text: $settings.styleGuideText, placeholder: "e-mail -> email\nGitHub")
        }
    }
}

/// A small multi-line editor in the settings' field style.
private struct TextBox: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder).font(.system(size: 12, design: .monospaced)).foregroundStyle(DS.textTertiary)
                    .padding(.horizontal, 9).padding(.vertical, 8)
            }
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
        }
        .frame(height: 84)
        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
    }
}
