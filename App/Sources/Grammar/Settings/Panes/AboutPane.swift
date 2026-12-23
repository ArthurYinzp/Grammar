import AppKit
import GrammarCore
import SwiftUI

/// Settings › About: version, build/commit, changelog, welcome guide, issue link and GPL-3.0 attribution.
struct AboutPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var updates: UpdateController

    private static let issuesURL = URL(string: "https://github.com/ArthurYinzp/Grammar/issues")!
    private static let repoURL = URL(string: "https://github.com/ArthurYinzp/Grammar")!
    private static let upstreamURL = URL(string: "https://github.com/mebokihq/meboki")!

    /// GPL-3.0, Sparkle and the word lists (`make-app.sh` copies them). Nil when run outside a bundle.
    private static let licensesFolder = Bundle.main.url(forResource: "Licenses", withExtension: nil)

    private var versionLabel: String {
        let short = UpdateController.currentVersion
        if let commit = Bundle.main.object(forInfoDictionaryKey: "GrammarCommit") as? String, !commit.isEmpty {
            return "\(short) (\(commit))"
        }
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 12)

            SettingsGroup {
                SettingsRow("Version") {
                    Text(versionLabel)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(DS.textSecondary)
                        .textSelection(.enabled)
                }
                SettingsDivider()
                SettingsRow("Release notes") {
                    Button("Changelog…", action: model.actions.showChangelog)
                        .buttonStyle(.ds(.secondary, small: true))
                }
                SettingsDivider()
                SettingsRow("Setup guide") {
                    Button("Welcome Guide…", action: model.actions.showWelcome)
                        .buttonStyle(.ds(.secondary, small: true))
                }
                if updates.isEnabled {
                    SettingsDivider()
                    SettingsRow("Software updates") {
                        Button(updates.available == nil ? "Check Now" : "Install…", action: model.actions.showUpdate)
                            .buttonStyle(.ds(updates.available == nil ? .secondary : .primary, small: true))
                            .disabled(!updates.canCheck)
                    }
                }
                SettingsDivider()
                SettingsRow("Feedback") {
                    Link("Report an Issue", destination: Self.issuesURL)
                        .font(DS.Font.small)
                        .foregroundStyle(DS.brand)
                }
            }

            SettingsGroupHeader("Licence")
            SettingsGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Open source under GPL-3.0")
                        .font(DS.Font.bodyMedium)
                        .foregroundStyle(DS.text)
                    Text("Grammar is a modified version of Meboki. The original project’s copyright and GPL-3.0 notices remain in effect.")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        Link("Source on GitHub", destination: Self.repoURL)
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.brand)
                        Link("Original Meboki project", destination: Self.upstreamURL)
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.brand)
                    }
                    .padding(.top, 2)
                    if let folder = Self.licensesFolder {
                        Button("Licence texts…") { NSWorkspace.shared.open(folder) }
                            .buttonStyle(.dsLink)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(size: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Grammar")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(DS.text)
                Text("Private English proofreading for macOS")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).fill(DS.group))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).strokeBorder(DS.separator, lineWidth: 0.5))
    }
}
