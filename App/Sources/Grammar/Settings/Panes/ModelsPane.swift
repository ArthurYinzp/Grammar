import GrammarCore
import SwiftUI

/// Settings › Models: Grammar checks basic errors with Apple's built-in model on this Mac when available, and reviews
/// complex grammar, long sentences, clarity, academic style, translation and the AI rate with DeepSeek
/// (`AdvancedChecker`). Where Apple's model can't answer, DeepSeek's base pipeline checks basic errors too.
/// Two groups: Apple Intelligence (status, a link to System Settings) and DeepSeek (key, model, test, balance).
struct ModelsPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppleSection(model: model)
            OllamaSection(model: model, settings: settings)
            DeepSeekSection(model: model, settings: settings)
        }
    }
}

// MARK: - Apple Intelligence

private struct AppleSection: View {
    @ObservedObject var model: SettingsModel

    private var availability: AppleModelAvailability { model.appleModel }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Apple Intelligence", first: true)
            SettingsGroup {
                HStack(spacing: 12) {
                    ModelGlyph(modelID: AppleIntelligence.id, initial: "A", size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AppleModel.displayName).font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                        Text(availability.isAvailable
                             ? String(localized: "On this Mac · spelling, punctuation and basic grammar")
                             : AppleIntelligence.statusText(availability, inUse: false))
                            .font(DS.Font.caption)
                            .foregroundStyle(availability.isAvailable ? DS.textSecondary : DS.catSpelling)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if availability.isAvailable {
                        Pill("Ready", kind: .success)
                    } else if availability == .notEnabled || availability == .modelNotReady {
                        Button("Open System Settings", action: model.actions.openAppleSettings)
                            .buttonStyle(.ds(.secondary, small: true))
                            .fixedSize()
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .accessibilityElement(children: .contain)
            }
        }
    }
}

// MARK: - Ollama (Tailscale / Remote)

private struct OllamaSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings

    private var status: OllamaStatus { model.ollamaStatus }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Ollama (Remote)")
            SettingsGroup {
                SettingsRow("Use Ollama for checks") {
                    SettingsSwitch(isOn: $settings.ollamaEnabled, label: "Use Ollama for checks")
                }
                SettingsDivider()
                SettingsRow(leading: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Server URL").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                        if settings.validatedOllamaURL == nil {
                            Text("Enter a valid http:// or https:// URL")
                                .font(DS.Font.caption).foregroundStyle(DS.catSpelling)
                        }
                    }
                }, control: {
                    TextField(OllamaClient.defaultBaseURLString, text: $settings.ollamaBaseURL)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(DS.text)
                        .padding(.horizontal, 8)
                        .frame(width: 220, height: 26)
                        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                        .accessibilityLabel("Ollama server URL")
                })
                SettingsDivider()
                SettingsRow("Model") {
                    TextField(OllamaClient.defaultModel, text: $settings.ollamaModel)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(DS.text)
                        .padding(.horizontal, 8)
                        .frame(width: 180, height: 26)
                        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                        .accessibilityLabel("Ollama model")
                }
                SettingsDivider()
                SettingsRow("Keep alive") {
                    TextField(OllamaClient.defaultKeepAlive, text: $settings.ollamaKeepAlive)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(DS.text)
                        .padding(.horizontal, 8)
                        .frame(width: 90, height: 26)
                        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                        .accessibilityLabel("Ollama keep alive")
                }
                SettingsDivider()
                HStack(spacing: 8) {
                    Text(statusLine)
                        .font(DS.Font.caption)
                        .foregroundStyle(statusColor)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Refresh", action: model.actions.refreshOllama)
                        .buttonStyle(.ds(.secondary, small: true))
                        .disabled(!settings.ollamaEnabled || settings.validatedOllamaURL == nil || status.isWaking)
                    Button(status.isWaking ? "Waking…" : "Wake Ollama", action: model.actions.wakeOllama)
                        .buttonStyle(.ds(.primary, small: true))
                        .disabled(!settings.ollamaEnabled || settings.validatedOllamaURL == nil || status.isWaking)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
            }
        }
        .onAppear {
            if settings.ollamaEnabled { model.actions.refreshOllama() }
        }
    }

    private var statusLine: String {
        if !settings.ollamaEnabled { return String(localized: "Disabled") }
        if settings.validatedOllamaURL == nil { return String(localized: "Invalid server URL") }
        if status.isWaking { return String(localized: "Waking model…") }
        if let err = status.errorMessage, !status.isOnline { return String(localized: "Offline · \(err)") }
        guard let at = status.checkedAt else { return String(localized: "Not checked yet") }
        let state = status.isOnline
            ? (status.isModelLoaded ? String(localized: "Online · Loaded") : String(localized: "Online · Unloaded"))
            : String(localized: "Offline")
        let latency = status.latencyMs.map { " · \($0) ms" } ?? ""
        let time = at.formatted(date: .omitted, time: .shortened)
        return "\(state)\(latency) · \(time)"
    }

    private var statusColor: Color {
        if !settings.ollamaEnabled { return DS.textSecondary }
        if settings.validatedOllamaURL == nil { return DS.catSpelling }
        if status.isWaking { return DS.brand }
        if status.isOnline { return status.isModelLoaded ? DS.ok : DS.catPunctuation }
        return status.checkedAt == nil ? DS.textSecondary : DS.catSpelling
    }
}

// MARK: - DeepSeek

private struct DeepSeekSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings
    @State private var keyDraft = ""
    @State private var keyError: String?
    @State private var customDraft = ""
    @State private var editingCustom = false

    private let provider = CloudProvider.deepSeek
    private var hasKey: Bool { model.savedKeys.contains(provider) }
    private var cloudModel: CloudModel { settings.cloudModel }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("DeepSeek")
            SettingsGroup {
                keyRow
                if hasKey {
                    SettingsDivider()
                    SettingsRow(leading: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Use DeepSeek for checks").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                            Text("DeepSeek has no zero-data-retention option and may retain text you send.")
                                .font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }, control: {
                        SettingsSwitch(isOn: $settings.onlineChecksEnabled, label: "Use DeepSeek for checks")
                    })
                }
                SettingsDivider()
                modelRow
                if editingCustom {
                    SettingsDivider()
                    customRow
                }
                SettingsDivider()
                testRow
                if hasKey {
                    SettingsDivider()
                    balanceRow
                }
            }
        }
    }

    // MARK: Key

    @ViewBuilder private var keyRow: some View {
        if hasKey {
            SettingsRow("API key") {
                Button("Remove") {
                    model.actions.removeKey(provider)
                    keyDraft = ""
                }
                .buttonStyle(.ds(.secondary, small: true))
            }
        } else {
            SettingsRow(leading: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("API key").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                    if let keyError {
                        Text(keyError).font(DS.Font.caption).foregroundStyle(DS.catSpelling)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Link("Get a key at \(provider.keysPage.host() ?? provider.name)", destination: provider.keysPage)
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.brand)
                    }
                }
            }, control: {
                HStack(spacing: 8) {
                    SecureField(provider.keyPlaceholder, text: $keyDraft)
                        .textFieldStyle(.plain)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.text)
                        .padding(.horizontal, 8)
                        .frame(width: 200, height: 26)
                        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                        .onSubmit(saveKey)
                        .accessibilityLabel("\(provider.name) API key")
                    Button("Save", action: saveKey)
                        .buttonStyle(.ds(.primary, small: true))
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .fixedSize()
            })
        }
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = provider.keyProblem(key) {
            keyError = problem
            return
        }
        if let error = model.actions.saveKey(key, provider) {
            keyError = error
            return
        }
        keyDraft = ""
        keyError = nil
    }

    // MARK: Model

    private var modelRow: some View {
        SettingsRow(String(localized: "Model")) {
            Menu {
                ForEach(CloudCatalog.models(for: provider)) { m in
                    Button {
                        setModel(m.id)
                    } label: {
                        if m.id == cloudModel.id { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
                Divider()
                Button(cloudModel.isCustom ? String(localized: "Other: \(cloudModel.id)…") : String(localized: "Other model ID…")) {
                    customDraft = cloudModel.isCustom ? cloudModel.id : ""
                    editingCustom = true
                }
            } label: {
                Text(cloudModel.name).font(DS.Font.small)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("DeepSeek model")
        }
    }

    private var customRow: some View {
        SettingsRow(String(localized: "Model ID")) {
            HStack(spacing: 8) {
                TextField("model", text: $customDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(DS.text)
                    .padding(.horizontal, 8)
                    .frame(width: 200, height: 26)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                    .onSubmit(saveCustom)
                Button("Set", action: saveCustom)
                    .buttonStyle(.ds(.primary, small: true))
                    .disabled(customDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel") { editingCustom = false }.buttonStyle(.ds(.secondary, small: true))
            }
            .fixedSize()
        }
    }

    private func saveCustom() {
        let id = customDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !id.contains(where: \.isWhitespace) else { return }
        setModel(id)
        editingCustom = false
    }

    private func setModel(_ id: String) {
        settings.cloudModelIDs[provider.rawValue] = id
        model.cloudTest[provider] = nil
    }

    // MARK: Test

    private var testRow: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(cloudModel.name) via \(provider.name)").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                testLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Test") { model.actions.testCloud(provider) }
                .buttonStyle(.ds(.secondary, small: true))
                .fixedSize()
                .disabled(!hasKey || model.cloudTest[provider] == .running)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var testLine: some View {
        switch model.cloudTest[provider] {
        case .running:
            HStack(spacing: 6) {
                DSSpinner()
                Text("Sending a test sentence…").font(DS.Font.caption).foregroundStyle(DS.textSecondary)
            }
        case .passed(let text):
            Text(text).font(DS.Font.caption).foregroundStyle(DS.ok).fixedSize(horizontal: false, vertical: true)
        case .failed(let text):
            Text(text).font(DS.Font.caption).foregroundStyle(DS.catSpelling).fixedSize(horizontal: false, vertical: true)
        case nil:
            Text(hasKey ? "Reviews deeper writing issues" : "Save a key to turn on the DeepSeek review")
                .font(DS.Font.caption).foregroundStyle(DS.textSecondary)
        }
    }

    // MARK: Balance

    private var balanceRow: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Balance").font(DS.Font.bodyMedium).foregroundStyle(DS.text)
                balanceDetail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .loaded(let b, _) = model.balance {
                Text(b.display)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(b.isAvailable ? DS.text : DS.catSpelling)
                    .textSelection(.enabled)
            }
            Button("Refresh", action: model.actions.refreshBalance)
                .buttonStyle(.ds(.secondary, small: true))
                .fixedSize()
                .disabled(model.balance == .loading)
            Link("Top Up", destination: provider.topUpPage)
                .font(DS.Font.small)
                .foregroundStyle(DS.brand)
                .fixedSize()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .accessibilityElement(children: .contain)
        .onAppear { if model.balance == .unknown { model.actions.refreshBalance() } }
    }

    @ViewBuilder private var balanceDetail: some View {
        switch model.balance {
        case .unknown:
            Text("Not checked yet").font(DS.Font.caption).foregroundStyle(DS.textSecondary)
        case .loading:
            HStack(spacing: 6) {
                DSSpinner()
                Text("Asking DeepSeek…").font(DS.Font.caption).foregroundStyle(DS.textSecondary)
            }
        case .loaded(let b, let at):
            Text(Self.detail(b, at: at)).font(DS.Font.caption)
                .foregroundStyle(b.isAvailable ? DS.textSecondary : DS.catSpelling)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let text):
            Text(text).font(DS.Font.caption).foregroundStyle(DS.catSpelling).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Topped up ¥100.00 · granted ¥10.00 · 14:02", or why checks stop.
    static func detail(_ b: DeepSeekBalance, at: Date) -> String {
        let time = at.formatted(date: .omitted, time: .shortened)
        guard b.isAvailable else {
            return String(localized: "Not enough balance: DeepSeek reviews stop until you top up · \(time)")
        }
        let parts = b.entries.map { e in
            String(localized: "Topped up \(DeepSeekBalance.Entry(currency: e.currency, total: e.toppedUp, granted: 0, toppedUp: 0).display) · granted \(DeepSeekBalance.Entry(currency: e.currency, total: e.granted, granted: 0, toppedUp: 0).display)")
        }
        return (parts + [time]).joined(separator: " · ")
    }
}
