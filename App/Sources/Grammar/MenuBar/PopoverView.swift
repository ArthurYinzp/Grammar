import AppKit
import Combine
import GrammarCore
import SwiftUI

/// The popover header's status line (§7.1).
struct PopoverStatus: Equatable {
    enum Kind: Equatable {
        /// `ok` dot: ready.
        case ready
        /// Spinner: loading, downloading or checking.
        case busy
        /// `catPunctuation` dot: paused in the frontmost app.
        case paused
        /// `catSpelling` dot: an error.
        case error
        /// `textTertiary` dot: the model isn't running.
        case idle
    }
    var kind: Kind
    var text: String
}

/// Live state the popover shows; `MenuBarController` keeps it current.
@MainActor
final class PopoverModel: ObservableObject {
    @Published var status = PopoverStatus(kind: .busy, text: String(localized: "Starting…"))
    @Published var modelID = ""
    /// "Apple Intelligence + DeepSeek", or the one that checks when only one can.
    @Published var modelName = ""
    /// The DeepSeek balance ("¥110.00"), nil until it is known or without a key.
    @Published var balance: String?
    /// The DeepSeek account has run out (its `is_available` is false): the balance shows in red.
    @Published var balanceLow = false
    /// The app checks run in (the frontmost app, or the last one before Grammar). Nil when unknown.
    @Published var appName: String?
    @Published var appBundleID: String?
    /// The global hotkey, as keycap glyphs.
    @Published var hotkey = "⌃⌥G"
    /// "0.2.0" when a new version is waiting (nil otherwise). `PopoverPanel` keeps it current.
    @Published var updateVersion: String?
    /// Remote Ollama monitor state shown only when Ollama is enabled.
    @Published var ollamaEnabled = false
    @Published var ollamaOnline = false
    @Published var ollamaLoaded = false
    @Published var ollamaWaking = false
    @Published var ollamaSummary = ""
}

struct PopoverActions {
    var check: () -> Void = {}
    /// Settings… and ⌘,: the last pane.
    var openSettings: () -> Void = {}
    /// The gear: Settings › General.
    var openGeneral: () -> Void = {}
    var openModels: () -> Void = {}
    var wakeOllama: () -> Void = {}
    var refreshOllama: () -> Void = {}
    /// The "Update available" row: the update window.
    var showUpdate: () -> Void = {}
    var quit: () -> Void = {}
}

/// Root of the popover window: the popover, popping in when `appear.shown` turns true.
struct PopoverRoot: View {
    @ObservedObject var model: PopoverModel
    @ObservedObject var settings: AppSettings
    var actions = PopoverActions()
    @ObservedObject var appear: AppearModel

    var body: some View {
        PopoverView(model: model, settings: settings, actions: actions)
            .modifier(PopInModifier(active: !appear.shown))
    }
}

/// The menu-bar popover (design_code.md §7, compact): width 320, padding 10, gap 8, glass, radius 20.
struct PopoverView: View {
    @ObservedObject var model: PopoverModel
    @ObservedObject var settings: AppSettings
    var actions = PopoverActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            updateRow
            checkButton
            tiles
            modelRow
            ollamaRow
            menuRows
        }
        .padding(10)
        .frame(width: 320)
        .background(GlassBackground(shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                                    cornerRadius: 20, interactive: true))
        .dsShadow(DS.windowShadow)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            AppIconView(size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Grammar").font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                HStack(spacing: 6) {
                    statusMark
                    Text(model.status.text).lineLimit(1).truncationMode(.tail)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(DS.textSecondary)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Button(action: actions.openGeneral) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DS.text)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(DS.control))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel("Settings")
        }
        .padding(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 2))
    }

    @ViewBuilder private var statusMark: some View {
        switch model.status.kind {
        case .busy:
            DSSpinner().scaleEffect(0.75).frame(width: 13, height: 13)
        case .ready: StatusDot(color: DS.ok)
        case .paused: StatusDot(color: DS.catPunctuation)
        case .error: StatusDot(color: DS.catSpelling)
        case .idle: StatusDot(color: DS.textTertiary)
        }
    }

    // MARK: Check button

    private var checkButton: some View {
        Button(action: actions.check) {
            HStack(spacing: 8) {
                Image(systemName: "sparkle").font(.system(size: 14, weight: .semibold)).frame(width: 16, height: 16)
                Text("Check focused field").font(.system(size: 13.5, weight: .semibold))
                Spacer(minLength: 0)
                Text(model.hotkey)
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.kbd, style: .continuous).fill(DS.kbdOnAccent))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(DS.onAccent)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                shape.fill(DS.brandGradient)
                    .overlay(InnerTopHighlight(shape: shape, color: DS.primaryHighlight))
                    .dsShadow(DS.checkButtonShadow)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScaleStyle(hoverBrightness: true))
        .dsKeyLabel("Check focused field", kbd: model.hotkey)
    }

    // MARK: Update

    /// A new version is waiting: one quiet row that opens the update window.
    @ViewBuilder private var updateRow: some View {
        if let version = model.updateVersion {
            Button(action: actions.showUpdate) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(DS.ok)
                    Text(UpdateText.available(version)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.text)
                    Spacer(minLength: 0)
                    Text("Install…").font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                }
                .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.ok.opacity(0.14)))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(UpdateText.available(version))
            .accessibilityHint("Opens the update window")
        }
    }

    // MARK: Tiles

    private var tiles: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                // Milestone B (§8.1): a review started with the hotkey follows typing.
                ToggleTile(symbol: "underline", title: String(localized: "Underline as I type"),
                           state: settings.underlineAsYouType ? String(localized: "On") : String(localized: "Off"),
                           isOn: settings.underlineAsYouType) {
                    settings.underlineAsYouType.toggle()
                }
                pauseTile
            }
            .fixedSize(horizontal: false, vertical: true)
            // Off: accuracy and grammar only. On: context-aware wording improvements.
            WideRow(title: String(localized: "Improve")) {
                SettingsSwitch(isOn: $settings.improve, label: "Improve")
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.control))
        }
    }

    @ViewBuilder private var pauseTile: some View {
        if let id = model.appBundleID {
            let paused = settings.isPaused(id)
            ToggleTile(symbol: "pause", title: String(localized: "Pause in \(model.appName ?? String(localized: "this app"))"),
                       state: paused ? String(localized: "Paused")
                           : settings.effectiveAppMode(id) == .manual ? String(localized: "Manual") : String(localized: "Checking"),
                       isOn: paused) {
                settings.setPaused(!paused, bundleID: id, name: model.appName)
            }
        } else {
            ToggleTile(symbol: "pause", title: String(localized: "Pause in this app"), state: String(localized: "No app in front"),
                       isOn: false) {}
                .disabled(true)
        }
    }

    // MARK: Model row

    private var modelRow: some View {
        Button(action: actions.openModels) {
            HStack(spacing: 10) {
                ModelGlyph(modelID: model.modelID, initial: String(model.modelName.prefix(1)), size: 26)
                Text(model.modelName).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Spacer(minLength: 0)
                if let balance = model.balance {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("Balance").font(DS.Font.footnote).foregroundStyle(DS.textSecondary)
                        Text(balance).font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(model.balanceLow ? DS.catSpelling : DS.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.control))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScaleStyle(hoverBrightness: true))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the models")
    }

    // MARK: Ollama monitor

    @ViewBuilder private var ollamaRow: some View {
        if model.ollamaEnabled {
            HStack(spacing: 8) {
                if model.ollamaWaking {
                    DSSpinner().scaleEffect(0.7).frame(width: 12, height: 12)
                } else {
                    StatusDot(color: model.ollamaOnline ? (model.ollamaLoaded ? DS.ok : DS.catPunctuation) : DS.catSpelling)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text("Ollama").font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.text)
                    Text(model.ollamaSummary)
                        .font(DS.Font.footnote)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: actions.refreshOllama) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(DS.control2))
                }
                .buttonStyle(PressScaleStyle())
                .disabled(model.ollamaWaking)
                .accessibilityLabel("Refresh Ollama status")

                Button(action: actions.wakeOllama) {
                    Text(model.ollamaWaking ? "Waking…" : "Wake Ollama")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(DS.onAccent)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.brand))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
                .disabled(model.ollamaWaking || settings.validatedOllamaURL == nil)
            }
            .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.control))
        }
    }

    // MARK: Menu rows

    private var menuRows: some View {
        VStack(spacing: 0) {
            MenuRow(title: String(localized: "Settings…"), shortcut: "⌘,", action: actions.openSettings)
            MenuRow(title: String(localized: "Quit Grammar"), shortcut: "⌘Q", action: actions.quit)
        }
        .padding(.top, 4)
        .overlay(alignment: .top) { DSSeparator() }
    }
}

// MARK: - Pieces

/// 7 pt dot with a 3 pt halo of the same color at 22%.
private struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color)
            .frame(width: 7, height: 7)
            .background(Circle().fill(color.opacity(0.22)).frame(width: 13, height: 13))
            .frame(width: 13, height: 13)
            .accessibilityHidden(true)
    }
}

/// A compact toggle tile: a round icon on the left, the title over the state. Radius 12, padding 8 10.
private struct ToggleTile: View {
    let symbol: String
    let title: String
    let state: String
    let isOn: Bool
    var dimmed = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isOn ? DS.onAccent : DS.text)
                    .frame(width: 24, height: 24)
                    .background {
                        if isOn { Circle().fill(DS.brandGradient) } else { Circle().fill(DS.control2) }
                    }
                VStack(alignment: .leading, spacing: 0) {
                    // Two lines for long titles (long app names); the row's tiles share one height.
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.text)
                        .lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(state).font(DS.Font.footnote).foregroundStyle(DS.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.control))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled && !dimmed ? 1 : 0.55)
        }
        .buttonStyle(PressScaleStyle(hoverBrightness: true))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(state)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A row in the settings group: label on the left, a control on the right. Padding 5 6 5 12.
private struct WideRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        // Title and control side by side; stacked when they don't fit the 320 pt popover.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleLine
                Spacer(minLength: 0)
                control
            }
            VStack(alignment: .leading, spacing: 6) {
                titleLine
                control.environment(\.dsSegmentedCompact, true)
            }
            .padding(.vertical, 3)
        }
        .padding(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var titleLine: some View {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.text)
    }
}

/// A menu row: padding 4 × 8, radius 6, 13 pt. On hover a `brand` fill with white text, like an NSMenu
/// highlight. The shortcut is right-aligned at 55% opacity.
private struct MenuRow: View {
    let title: String
    var shortcut: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(DS.Font.body)
                Spacer(minLength: 0)
                if let shortcut {
                    Text(shortcut).font(.system(size: 12)).opacity(hovering ? 1 : 0.55)
                }
            }
            .foregroundStyle(hovering ? DS.onAccent : DS.text)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? DS.brand : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .dsKeyLabel(title, kbd: shortcut)
    }
}

/// Pressed: scale .97. Optional hover: brightness .96 (−0.04).
private struct PressScaleStyle: ButtonStyle {
    var hoverBrightness = false
    func makeBody(configuration: Configuration) -> some View {
        PressScaleBody(configuration: configuration, hoverBrightness: hoverBrightness)
    }
}

private struct PressScaleBody: View {
    let configuration: ButtonStyleConfiguration
    let hoverBrightness: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .brightness(isEnabled && hoverBrightness && hovering ? -0.04 : 0)
            .scaleEffect(isEnabled && configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

// MARK: - Panel

/// The popover window (§7): a borderless non-activating panel with no arrow, 6 pt below the menu bar,
/// centered on the status item and clamped to the screen with 8 pt margins. It becomes key without
/// activating Grammar (so Esc, ⌘, and ⌘Q reach it while the frontmost app stays frontmost), and closes
/// on Esc, a click outside, another app coming forward, or `hide()`.
@MainActor
final class PopoverPanel {
    let model = PopoverModel()
    /// Called whenever the popover closes, however it closed.
    var onHide: (() -> Void)?

    private let settings: AppSettings
    private let appear = AppearModel()
    private let hosted: HostedPanel<PopoverRoot>
    private var panel: NSPanel { hosted.panel }
    private var actions = PopoverActions()
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var generation = 0
    private var updateSub: AnyCancellable?

    init(settings: AppSettings) {
        self.settings = settings
        hosted = HostedPanel(PopoverRoot(model: model, settings: settings, appear: appear), canBecomeKey: true)
        panel.level = .statusBar
        panel.setAccessibilityLabel("Grammar")
        updateSub = UpdateController.shared.$available.receive(on: DispatchQueue.main)
            .sink { [weak self] v in self?.model.updateVersion = v }
    }

    var isVisible: Bool { panel.isVisible }
    var windowNumber: Int { panel.windowNumber }
    #if DEBUG
    var debugWindow: NSWindow? { panel }
    #endif

    /// Each action closes the popover first.
    func setActions(_ a: PopoverActions) {
        actions = PopoverActions(
            check: { [weak self] in self?.hide(animated: false); a.check() },
            openSettings: { [weak self] in self?.hide(animated: false); a.openSettings() },
            openGeneral: { [weak self] in self?.hide(animated: false); a.openGeneral() },
            openModels: { [weak self] in self?.hide(animated: false); a.openModels() },
            wakeOllama: { a.wakeOllama() },
            refreshOllama: { a.refreshOllama() },
            showUpdate: { [weak self] in self?.hide(animated: false); a.showUpdate() },
            quit: { a.quit() })
    }

    /// Shows the popover under `item` (the status item's screen frame) on `screen`.
    func show(under item: CGRect, screen: NSScreen?) {
        generation += 1
        let gen = generation
        appear.shown = false
        let size = hosted.setRoot(PopoverRoot(model: model, settings: settings, actions: actions, appear: appear))
        let frame = screen?.frame ?? NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var x = item.midX - size.width / 2
        x = max(frame.minX + 8, min(x, frame.maxX - 8 - size.width))
        let top = item.minY - 6
        hosted.place(shapeOrigin: CGPoint(x: x, y: top - size.height))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen, self.panel.isVisible else { return }
            withAnimation(DS.Motion.popIn) { self.appear.shown = true }
        }
    }

    /// Fades out over 0.15 s (instant with Reduce Motion, or when `animated` is false). Ordering the key panel
    /// out gives the keyboard back to the frontmost app.
    func hide(animated: Bool = true) {
        generation += 1
        let gen = generation
        removeMonitors()
        guard panel.isVisible else { return }
        onHide?()
        if !animated || DS.Motion.reduceMotion {
            panel.orderOut(nil)
            appear.shown = false
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.appear.shown = false
            }
        })
    }

    private func installMonitors() {
        removeMonitors()
        // Keys aimed at the popover: Esc closes it, ⌘, opens Settings, ⌘Q quits.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.windowNumber == self.panel.windowNumber else { return false }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 53 {
                    self.hide()
                    return true
                }
                if flags == .command, let key = event.charactersIgnoringModifiers {
                    if key == "," { self.actions.openSettings(); return true }
                    if key == "q" { self.actions.quit(); return true }
                }
                return false
            }
            return handled ? nil : event
        }
        // A click anywhere outside Grammar closes it. Clicks on the status item are local events: the
        // item toggles the popover itself.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func removeMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        mouseMonitor = nil
    }
}
