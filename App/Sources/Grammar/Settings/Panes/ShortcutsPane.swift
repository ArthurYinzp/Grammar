import GrammarCore
import SwiftUI

/// Settings › Shortcuts (design_code.md §8.5): the global hotkey, and the popup keys. Every key can be
/// recorded again; the popup keys have a Restore Defaults.
struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Global", first: true)
            SettingsGroup {
                featureRow(.check) {
                    HotkeyField(model: model, shortcut: settings.hotkey, target: nil, actionTitle: Feature.check.title)
                }
                SettingsDivider()
                featureRow(.document) {
                    KeyField(glyphs: ["⌃", "⌥", "D"])
                }
                SettingsDivider()
                featureRow(.rewrite) {
                    KeyField(glyphs: ["⌃", "⌥", "P"])
                }
                SettingsDivider()
                featureRow(.snippets) {
                    KeyField(glyphs: ["⌃", "⌥", "E"])
                }
            }

            SettingsGroupHeader("In the popup")
            SettingsGroup {
                ForEach(Array(PopupAction.allCases.enumerated()), id: \.element) { i, action in
                    if i > 0 { SettingsDivider() }
                    SettingsRow(action.title) {
                        HotkeyField(model: model, shortcut: settings.popupKeys[action], target: action, actionTitle: action.title)
                    }
                }
                SettingsDivider()
                SettingsRow("Default popup keys") {
                    Button("Restore defaults") {
                        settings.popupKeys = .default
                        model.showToast(.info, String(localized: "Popup keys restored"))
                    }
                    .buttonStyle(.ds(.secondary, small: true))
                    .disabled(settings.popupKeys == .default)
                }
            }
        }
    }

    private func featureRow(_ feature: Feature, @ViewBuilder key: () -> some View) -> some View {
        SettingsRow(leading: { SettingsLabel(feature) }, control: {
            HStack(spacing: 10) {
                if model.takenShortcuts.contains(feature) {
                    StatusLine(kind: .warning, text: String(localized: "Taken by another app"), font: DS.Font.small)
                }
                key()
            }
        })
    }
}

extension PopupAction {
    /// The action's name in Settings › Shortcuts and in the recorder's messages.
    var title: String {
        switch self {
        case .applyAll: String(localized: "Apply all fixes")
        case .applyOne: String(localized: "Apply this fix")
        case .ignore: String(localized: "Ignore")
        case .previous: String(localized: "Previous fix")
        case .next: String(localized: "Next fix")
        case .close: String(localized: "Close")
        }
    }
}

/// A shortcut field (§8.5): one keycap per key; a click records a new shortcut ("Type a new shortcut…" in
/// brand semibold with a 2 pt brand ring). `target`: the popup key it sets, nil for the global hotkey.
/// `SettingsWindowController` takes the key presses.
struct HotkeyField: View {
    @ObservedObject var model: SettingsModel
    let shortcut: Shortcut
    let target: PopupAction?
    var actionTitle: String = ""

    private var recording: Bool { model.recording && model.recordingTarget == target }

    private var spokenLabel: String {
        if recording {
            return actionTitle.isEmpty
                ? String(localized: "Type a new shortcut")
                : String(localized: "\(actionTitle), type a new shortcut")
        }
        let key = Kbd.spoken(shortcut.display)
        return actionTitle.isEmpty
            ? String(localized: "Shortcut \(key)")
            : String(localized: "\(actionTitle), shortcut \(key)")
    }

    private var spokenHint: String {
        target == .close
            ? String(localized: "Click to record a new shortcut. Click again to cancel.")
            : String(localized: "Click to record a new shortcut. Escape cancels.")
    }

    var body: some View {
        Button {
            if recording {
                model.recording = false
            } else {
                model.recordingTarget = target
                model.recording = true
            }
        } label: {
            Group {
                if recording {
                    Text("Type a new shortcut…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.brand)
                        .padding(.horizontal, 10)
                        // Same height as the keycaps, so the row doesn't jump.
                        .frame(height: 31)
                } else {
                    HStack(spacing: 3) {
                        ForEach(shortcut.glyphs.indices, id: \.self) { i in
                            Text(shortcut.glyphs[i])
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(DS.text)
                                .fixedSize()
                                .padding(.vertical, 4)
                                .padding(.horizontal, 7)
                                .background(RoundedRectangle(cornerRadius: DS.Radius.kbd, style: .continuous)
                                    .fill(DS.control))
                        }
                    }
                    .padding(4)
                }
            }
            .background(KeyFieldBackground(recording: recording))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(spokenHint)
    }
}
