import GrammarChecks
import SwiftUI

/// Settings › Skills: the live folder of editable detection rules, their switches and validation errors.
struct SkillsPane: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var skills: SkillsStore
    @State private var confirmingRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Skills folder", first: true)
            SettingsGroup {
                SettingsRow("Editable rules") {
                    HStack(spacing: 6) {
                        Button("New Skill") { skills.createFromTemplate() }
                            .buttonStyle(.ds(.primary, small: true))
                        Button("Open Folder") { skills.openFolder() }
                            .buttonStyle(.ds(.secondary, small: true))
                    }
                }
                SettingsDivider()
                SettingsRow("Reload") {
                    Button("Reload") { skills.reload() }
                        .buttonStyle(.ds(.secondary, small: true))
                }
                SettingsDivider()
                SettingsRow("Bundled skills") {
                    Button("Restore…") { confirmingRestore = true }
                        .buttonStyle(.ds(.secondary, small: true))
                }
            }

            if !skills.problems.isEmpty {
                SettingsGroupHeader("Needs attention")
                SettingsGroup {
                    ForEach(Array(skills.problems.enumerated()), id: \.element.id) { index, problem in
                        if index > 0 { SettingsDivider() }
                        SettingsRow(leading: {
                            SettingsLabel(title: problem.file?.lastPathComponent ?? String(localized: "Skill file"))
                        }, control: {
                            HStack(spacing: 8) {
                                Text(problem.message)
                                    .font(DS.Font.caption)
                                    .foregroundStyle(DS.catSpelling)
                                    .lineLimit(2)
                                if let file = problem.file, FileManager.default.fileExists(atPath: file.path) {
                                    Button("Show") { skills.reveal(file) }
                                        .buttonStyle(.ds(.secondary, small: true))
                                }
                            }
                        })
                    }
                }
            }

            SettingsGroupHeader("Installed skills")
            SettingsGroup {
                if skills.skills.isEmpty {
                    SettingsRow("No valid skills yet") { EmptyView() }
                } else {
                    ForEach(Array(skills.skills.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { SettingsDivider() }
                        SkillRow(item: item, isOn: toggle(item)) { skills.open(item) }
                    }
                }
            }

            SettingsGroupHeader("Template")
            SettingsGroup {
                SettingsRow("Custom skill template") {
                    Button("Open Template") { skills.openTemplate() }
                        .buttonStyle(.ds(.secondary, small: true))
                }
            }
        }
        .alert("Restore bundled Skills?", isPresented: $confirmingRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Bundled Skills", role: .destructive) { skills.restoreBundled() }
        } message: {
            Text("Edited built-in Skills will be replaced by the versions shipped with this app. Custom Skills are not touched.")
        }
    }

    private func toggle(_ item: SkillsStore.Installed) -> Binding<Bool> {
        Binding(get: {
            settings.isSkillOn(item.id, default: item.definition.document.enabled)
        }, set: {
            settings.setSkill(item.id, on: $0)
        })
    }
}

/// One installed skill: its live switch, human description, category/rule summary, and an Edit button that opens
/// the actual JSON file in the user's default editor.
private struct SkillRow: View {
    let item: SkillsStore.Installed
    @Binding var isOn: Bool
    let onEdit: () -> Void

    var body: some View {
        let d = item.definition.document
        let ruleSummary = item.ruleCount == 1
            ? String(localized: "1 rule")
            : String(localized: "\(item.ruleCount) rules")
        let source = item.isBuiltin
            ? (item.isModified ? String(localized: "Built in · Edited") : String(localized: "Built in"))
            : String(localized: "Custom")
        SettingsRow(leading: {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                if !d.description.isEmpty {
                    Text(d.description)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(ruleSummary) · \(item.definition.category.title) · \(source)")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.textTertiary)
            }
        }, control: {
            HStack(spacing: 8) {
                Button("Edit", action: onEdit)
                    .buttonStyle(.ds(.secondary, small: true))
                    .accessibilityLabel(String(localized: "Edit \(d.name)"))
                SettingsSwitch(isOn: $isOn, label: d.name)
            }
        })
    }
}
