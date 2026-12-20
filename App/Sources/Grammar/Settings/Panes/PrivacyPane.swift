import GrammarCore
import SwiftUI

/// Settings › Privacy (design_code.md §8.6): the hero card and what leaves the Mac (remote Ollama or DeepSeek).
struct PrivacyPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero.padding(.bottom, 6)
            SettingsGroup {
                if let destination = activeRemoteDestination {
                    SettingsRow("Text sent off this Mac") {
                        Pill(String(localized: "To \(destination)"), kind: .brand)
                    }
                } else if hasOnDemandDeepSeek {
                    SettingsRow("Text sent off this Mac") {
                        Pill(String(localized: "On demand only"), kind: .neutral)
                    }
                } else {
                    SettingsRow("Text sent to the internet") {
                        Pill(settings.ollamaEnabled && settings.validatedOllamaURL != nil
                             ? String(localized: "Searches only") : String(localized: "Never"), kind: .success)
                    }
                }
                if model.savedKeys.contains(.deepSeek), !settings.ollamaEnabled {
                    SettingsDivider()
                    SettingsRow(leading: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("DeepSeek data retention").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                            Text("DeepSeek has no zero-data-retention option and may retain requests you send.")
                                .font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }, control: { EmptyView() })
                }
                SettingsDivider()
                if updates.isEnabled {
                    SettingsRow(UpdateText.privacyTitle) {
                        Pill(updates.automaticChecks ? String(localized: "Once a day") : String(localized: "Off"))
                    }
                    SettingsDivider()
                }
                SettingsRow(leading: {
                    SettingsLabel(title: String(localized: "Logs"))
                }, control: {
                    HStack(spacing: 12) {
                        Button("Show in Finder", action: model.actions.showLogs).buttonStyle(.ds(.secondary, small: true))
                        SettingsSwitch(isOn: $settings.logEnabled, label: "Logs")
                    }
                })
                SettingsDivider()
                SettingsRow("Short text snippets in logs") {
                    SettingsSwitch(isOn: $settings.logSnippets, label: "Short text snippets in logs")
                        .disabled(!settings.logEnabled)
                }
                .opacity(settings.logEnabled ? 1 : 0.5)
            }
        }
    }

    /// Automatic/hotkey checks leave this Mac (remote non-loopback Ollama or enabled DeepSeek).
    private var activeRemoteDestination: String? {
        if settings.ollamaEnabled {
            guard let url = settings.validatedOllamaURL, !OllamaClient.isLoopback(url) else { return nil }
            return "Ollama"
        }
        if model.savedKeys.contains(.deepSeek), settings.onlineChecksEnabled { return settings.cloudProvider.name }
        return nil
    }

    /// DeepSeek key saved with automatic online checks switched off: manual Document/Paragraph buttons still send.
    private var hasOnDemandDeepSeek: Bool {
        !settings.ollamaEnabled && model.savedKeys.contains(.deepSeek) && !settings.onlineChecksEnabled
    }

    private var heroTitle: String {
        if let remote = activeRemoteDestination {
            return String(localized: "Checks also go to \(remote)")
        }
        if hasOnDemandDeepSeek {
            return String(localized: "Typing checks stay on this Mac")
        }
        if settings.ollamaEnabled, settings.validatedOllamaURL != nil {
            return String(localized: "Checks run on this Mac")
        }
        return String(localized: "Your text never leaves this Mac")
    }

    private var heroSubtitle: String? {
        if hasOnDemandDeepSeek {
            return String(localized: "Document panel and paragraph action buttons still send to DeepSeek when you click them.")
        }
        // The model is local, but the document panel's searches need the publication indexes.
        if settings.ollamaEnabled, activeRemoteDestination == nil, settings.validatedOllamaURL != nil {
            return String(localized: "Only the source and similarity searches you start send short queries to Crossref and OpenAlex.")
        }
        return nil
    }

    /// Padding 18, radius 16, `ok` 16% → `catGrammar` 12% at 135°, a 52 pt badge with a white lock or cloud.
    private var hero: some View {
        let remote = activeRemoteDestination != nil
        return HStack(spacing: 16) {
            Circle()
                .fill(LinearGradient(colors: [Color(nsColor: .hex(0x5EE08A)), DS.ok],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Image(systemName: remote ? "cloud" : "lock").font(.system(size: 22, weight: .semibold)).foregroundStyle(DS.onAccent))
                .frame(width: 52, height: 52)
                .shadow(color: DS.ok.opacity(0.5), radius: 8, x: 0, y: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(heroTitle)
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(DS.text)
                if let sub = heroSubtitle {
                    Text(sub)
                        .font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
            .fill(LinearGradient(colors: [DS.ok.opacity(0.16), DS.catGrammar.opacity(0.12)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)))
        .accessibilityElement(children: .combine)
    }
}
