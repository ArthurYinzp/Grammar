import GrammarCore
import SwiftUI

/// Settings › General (design_code.md §8.1): popup style picker, Return key, App group, updates, logs.
struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var updates: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Correction popup", first: true)
            SettingsGroup {
                PopupStylePicker(selection: $settings.popupStyle)
                // A looping demo of the picked style, as in the HTML reference.
                PopupPreview(style: settings.popupStyle, reasons: settings.explainFixes)
                    .padding(EdgeInsets(top: 0, leading: 14, bottom: 14, trailing: 14))
                SettingsDivider()
                SettingsRow("Apply keys") {
                    HStack(spacing: 8) {
                        KeyField(glyphs: settings.popupKeys[.applyAll].glyphs).explained(PopupAction.applyAll.title)
                        KeyField(glyphs: settings.popupKeys[.applyOne].glyphs).explained(PopupAction.applyOne.title)
                        Button("Customize…") { model.pane = .shortcuts }
                            .buttonStyle(.ds(.secondary, small: true))
                    }
                }
            }

            SettingsGroupHeader("App")
            SettingsGroup {
                SettingsRow("Launch at login") {
                    SettingsSwitch(isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { on in
                            if let error = model.actions.setLaunchAtLogin(on) { model.showToast(.error, error) }
                        }), label: String(localized: "Launch at login"))
                }
                SettingsDivider()
                SettingsRow("Show in menu bar") {
                    SettingsSwitch(isOn: $settings.showInMenuBar, label: String(localized: "Show in menu bar"))
                }
                SettingsDivider()
                // Milestone B step 2: a review started with the hotkey follows typing. Checking any field on its
                // own (FocusTracker) is the next step.
                SettingsRow("Underline mistakes as I type") {
                    SettingsSwitch(isOn: $settings.underlineAsYouType, label: String(localized: "Underline mistakes as I type"))
                }
                SettingsDivider()
                SettingsRow("Bar beside the paragraph") {
                    SettingsSwitch(isOn: $settings.paragraphBar, label: String(localized: "Bar beside the paragraph"))
                }
            }

            // Official builds only: a build from source has no updater.
            if updates.isEnabled {
                SettingsGroupHeader("Updates")
                SettingsGroup {
                    SettingsRow(UpdateText.automaticChecks) {
                        SettingsSwitch(isOn: $updates.automaticChecks, label: UpdateText.automaticChecks)
                    }
                    SettingsDivider()
                    SettingsRow(UpdateText.automaticInstall) {
                        SettingsSwitch(isOn: $updates.automaticInstall, label: UpdateText.automaticInstall)
                            .disabled(!updates.automaticChecks)
                            .opacity(updates.automaticChecks ? 1 : 0.5)
                    }
                    SettingsDivider()
                    SettingsRow(updates.available.map(UpdateText.available) ?? String(localized: "Version \(UpdateController.currentVersion)")) {
                        Button(updates.available == nil ? "Check now" : "Install…") { model.actions.showUpdate() }
                            .buttonStyle(.ds(updates.available == nil ? .secondary : .primary, small: true))
                            .disabled(!updates.canCheck)
                    }
                }
            }

            SettingsGroupHeader("Logs")
            SettingsGroup {
                SettingsRow("Logs") {
                    HStack(spacing: 12) {
                        Button("Show in Finder", action: model.actions.showLogs).buttonStyle(.ds(.secondary, small: true))
                        SettingsSwitch(isOn: $settings.logEnabled, label: String(localized: "Logs"))
                    }
                }
                .explained(String(localized: "Kept for \(LogFile.keptDays) days"))
                SettingsDivider()
                SettingsRow("Short text snippets in logs") {
                    SettingsSwitch(isOn: $settings.logSnippets, label: String(localized: "Short text snippets in logs"))
                        .disabled(!settings.logEnabled)
                }
                .opacity(settings.logEnabled ? 1 : 0.5)
            }
        }
    }
}

// MARK: - Popup style picker

/// Three cards in a 3-column grid, gap 12, padding 14 (§8.1).
/// Every style is available immediately.
struct PopupStylePicker: View {
    @Binding var selection: PopupStyle
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(PopupStyle.allCases, id: \.self) { style in
                PickerCard(style: style, selected: style == selection) {
                    selection = style
                }
            }
        }
        .padding(14)
    }
}

private struct PickerCard: View {
    let style: PopupStyle
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                PickerArt(style: style)
                    .frame(height: 96)
                    .brightness(hovering ? 0.02 : 0)
                    .overlay {
                        let shape = RoundedRectangle(cornerRadius: DS.Radius.suggestion, style: .continuous)
                        if selected {
                            shape.inset(by: -1.25).strokeBorder(DS.brand, lineWidth: 2.5)
                        } else {
                            shape.strokeBorder(DS.separator, lineWidth: 0.5)
                        }
                    }
                HStack(spacing: 6) {
                    if selected {
                        Circle().fill(DS.brandGradient)
                            .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(DS.onAccent))
                            .frame(width: 16, height: 16)
                    }
                    Text(name).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var name: String { style.title }
}

/// The picker's mini art (HTML `.art`): a soft wallpaper, a mini window with three lines (the middle one
/// underlined in `catGrammar`), and the style's popup drawn with shapes.
private struct PickerArt: View {
    let style: PopupStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                MiniWallpaper()
                miniWindow(width: w - 24)
                    .offset(x: 12, y: 18)
                popup(width: w)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.suggestion, style: .continuous))
    }

    private func miniWindow(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            line(width * 0.86 - 20)
            line((width - 20) * 0.7)
                .overlay(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 1).fill(DS.catGrammar)
                        .frame(width: (width - 20) * 0.7 * 0.28, height: 2)
                        .offset(x: (width - 20) * 0.7 * 0.3, y: 3)
                }
            line((width - 20) * 0.54)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .frame(width: width, height: 96 - 18 + 6, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.window)
            .shadow(color: .black.opacity(0.18), radius: 5, x: 0, y: 4))
    }

    private func line(_ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(DS.control2).frame(width: max(0, width), height: 5)
    }

    @ViewBuilder private func popup(width w: CGFloat) -> some View {
        let glass = RoundedRectangle(cornerRadius: 8, style: .continuous)
        switch style {
        case .card:
            glass.fill(DS.glassStrong)
                .overlay(glass.stroke(DS.edge, lineWidth: 0.5))
                .overlay(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 4).fill(DS.brandGradient)
                        .frame(width: w * 0.58 * 0.34, height: 8)
                        .padding(6)
                }
                .frame(width: w * 0.58, height: 34)
                .shadow(color: .black.opacity(0.22), radius: 6, x: 0, y: 5)
                .offset(x: w * 0.34, y: 44)
        case .bubble:
            ZStack(alignment: .topLeading) {
                Rectangle().fill(DS.glassStrong)
                    .frame(width: 8, height: 8)
                    .rotationEffect(.degrees(45))
                    .offset(x: 16, y: -4)
                glass.fill(DS.glassStrong)
                    .overlay(glass.stroke(DS.edge, lineWidth: 0.5))
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: 3).fill(DS.catGrammar).frame(height: 9)
                            .padding(.horizontal, 6).padding(.top, 7)
                    }
                    .frame(width: w * 0.44, height: 30)
            }
            .shadow(color: .black.opacity(0.22), radius: 6, x: 0, y: 5)
            .offset(x: w * 0.28, y: 48)
        case .island:
            Capsule().fill(DS.hud)
                .overlay(alignment: .trailing) {
                    Capsule().fill(DS.brandGradient).frame(width: w * 0.62 * 0.24, height: 6).padding(.trailing, 4)
                }
                .frame(width: w * 0.62, height: 14)
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 3)
                .offset(x: w * 0.19, y: 5)
        }
    }
}

/// The mock wallpaper in miniature: peach top-left, pink top-right, cyan bottom-right, lilac bottom-left.
private struct MiniWallpaper: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let base: [UInt32] = dark ? [0x1A1222, 0x120F1C, 0x0B1A20] : [0xFFE6D6, 0xFFD3E2, 0xD3F1F6]
        let blobs: [(UInt32, UnitPoint)] = dark
            ? [(0x8A3A1E, .topLeading), (0x7A2E5C, .topTrailing), (0x0F6170, .bottomTrailing), (0x3B2A8C, .bottomLeading)]
            : [(0xFFB287, .topLeading), (0xFF77A9, .topTrailing), (0x5ED0E6, .bottomTrailing), (0xB79CFF, .bottomLeading)]
        ZStack {
            LinearGradient(colors: base.map { Color(nsColor: .hex($0)) }, startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(blobs.indices, id: \.self) { i in
                RadialGradient(colors: [Color(nsColor: .hex(blobs[i].0)).opacity(0.85), .clear],
                               center: blobs[i].1, startRadius: 0, endRadius: 90)
            }
        }
    }
}
