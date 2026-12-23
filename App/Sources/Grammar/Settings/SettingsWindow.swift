import AppKit
import GrammarCore
import Combine
import SwiftUI

// MARK: - Views

/// The Settings window content: the floating glass sidebar and the content pane (§8).
struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var skills: SkillsStore

    /// The widest a pane's rows get (§8: the content area is 560 at the default 800 width).
    static let maxPaneWidth: CGFloat = 708

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: 224)
            // `minWidth: 0`: a pane wider than the content area must never widen the HStack, or the whole
            // layout is re-centered at a fractional x and the sidebar icons shift inside their squares.
            content
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        // A new color tone redraws the whole window, so every brand and category color picks it up at once.
        .id(settings.colorTone)
        .padding(8)
        .frame(minWidth: SettingsWindowController.minSize.width, maxWidth: .infinity,
               minHeight: SettingsWindowController.minSize.height, maxHeight: .infinity)
        .background(DS.window)
        .overlay(alignment: .bottom) {
            if let t = model.toast {
                ToastView(kind: t.kind, title: t.title)
                    .environment(\.dsGlassBlending, .withinWindow)
                    .padding(.bottom, 24)
                    .transition(.dsPopIn)
                    .id(t.id)
            }
        }
        .ignoresSafeArea()
        .onChange(of: model.pane) { _, p in
            settings.lastSettingsPane = p.rawValue
            model.recording = false
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title stays put: the window's (taller) title bar covers it, so nothing clickable
            // scrolls under there.
            Text(model.pane.title)
                .font(DS.Font.paneTitle)
                .foregroundStyle(DS.text)
                .padding(EdgeInsets(top: 20, leading: 26, bottom: 16, trailing: 26))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                // Rows stop growing at `maxPaneWidth` in a wide window; the scroll view (and its
                // scroller) still spans the whole content area.
                pane
                    .frame(maxWidth: Self.maxPaneWidth, alignment: .leading)
                    .padding(EdgeInsets(top: 0, leading: 26, bottom: 24, trailing: 26))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var pane: some View {
        switch model.pane {
        case .general: GeneralPane(model: model, settings: settings, updates: model.updates)
        case .appearance: AppearancePane(settings: settings)
        case .writing: WritingPane(settings: settings)
        case .skills: SkillsPane(settings: settings, skills: skills)
        case .models: ModelsPane(model: model, settings: settings)
        case .apps: AppsPane(settings: settings)
        case .shortcuts: ShortcutsPane(model: model, settings: settings)
        case .privacy: PrivacyPane(model: model, settings: settings, updates: model.updates)
        case .about: AboutPane(model: model, updates: model.updates)
        #if DEBUG
        case .debug: DebugPane(model: model, settings: settings)
        #endif
        }
    }
}

/// Sidebar (§8): traffic lights space, search field, pane items. Radius 14, sidebar glass, padding 12 × 10.
private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // The window's traffic lights sit here (moved by `SettingsWindowController`).
            Color.clear.frame(height: 12).padding(EdgeInsets(top: 4, leading: 6, bottom: 14, trailing: 6))
            searchField.padding(.bottom, 8)
            ForEach(visiblePanes) { p in
                SidebarItem(pane: p, selected: p == model.pane) { model.pane = p }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(GlassBackground(shape: RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous),
                                    tint: DS.sidebar, cornerRadius: DS.Radius.tile))
        .onChange(of: model.search) { _, q in
            // Keep a matching pane selected while searching.
            if !model.pane.matches(q), let first = SettingsPane.allCases.first(where: { $0.matches(q) }) {
                model.pane = first
            }
        }
    }

    private var visiblePanes: [SettingsPane] { SettingsPane.allCases.filter { $0.matches(model.search) } }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(DS.textSecondary)
            TextField("Search", text: $model.search)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .foregroundStyle(DS.text)
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(DS.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
    }
}

/// Sidebar item: padding 5 × 8, radius 8, 13 pt, gap 9, a 22 pt colored icon square (radius 6). Selected:
/// `brandSoft` fill and semibold text.
private struct SidebarItem: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                let square = RoundedRectangle(cornerRadius: DS.Radius.iconSquare, style: .continuous)
                square.fill(pane.color)
                    .overlay(InnerTopHighlight(shape: square, color: .white.opacity(0.3)))
                    .overlay(Image(systemName: pane.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.onAccent))
                    .frame(width: 22, height: 22)
                Text(pane.title)
                    .font(selected ? DS.Font.bodySemibold : DS.Font.body)
                    .foregroundStyle(DS.text)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                .fill(selected ? DS.brandSoft : hovering ? DS.hover : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Window

/// The Settings window (§8): 800 × 580 by default, resizable down to 800 × 500, the size remembered
/// (`AppSettings.settingsWindowSize`; it always opens centered), full-size content, transparent title bar,
/// the traffic lights moved into the floating sidebar. Opening it activates Grammar (as Settings windows do); closing it gives the
/// keyboard back to the app the user was in. While it is key, a small main menu gives it ⌘, ⌘W ⌘Q and the
/// Edit keys; the menu is removed again so the popups' keys stay untouched.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model: SettingsModel
    /// The window closed (give the keyboard back to the previous app).
    var onClose: (() -> Void)?

    private let settings: AppSettings
    private let skills: SkillsStore
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var observers: Set<AnyCancellable> = []
    private lazy var mainMenu = makeMainMenu()

    init(model: SettingsModel, settings: AppSettings, skills: SkillsStore) {
        self.model = model
        self.settings = settings
        self.skills = skills
        super.init()
        model.$recording.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.recordingChanged(on) }
            .store(in: &observers)
    }

    var isVisible: Bool { window?.isVisible == true }
    #if DEBUG
    /// The window, for the DEBUG `--settings-demo` mode.
    var debugWindow: NSWindow? { window }
    #endif
    var windowNumber: Int { window?.windowNumber ?? -1 }

    /// Shows the window on `pane` (or the last one) and activates the app.
    func show(pane: SettingsPane? = nil, activate: Bool = true) {
        if let pane { model.pane = pane }
        let w = window ?? makeWindow()
        window = w
        if !w.isVisible { w.center() }
        if activate {
            // An accessory app can't take the focus from the active app on macOS 14+ (cooperative
            // activation refuses it). While Settings is open the app is a regular app, with a Dock icon,
            // as other menu-bar apps do; closing Settings makes it an accessory again.
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            NSApp.activate(ignoringOtherApps: true)
        }
        w.makeKeyAndOrderFront(nil)
        layoutTrafficLights()
    }

    func close() { window?.performClose(nil) }

    deinit {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
    }

    static let defaultSize = NSSize(width: 800, height: 580)
    static let minSize = NSSize(width: 800, height: 500)

    /// The size to open at: the remembered one, at least `minSize`, and no bigger than the screen's visible
    /// area (a size saved on a larger display).
    private func openingSize(on screen: NSScreen?) -> NSSize {
        var s = settings.settingsWindowSize ?? Self.defaultSize
        s.width = max(s.width, Self.minSize.width)
        s.height = max(s.height, Self.minSize.height)
        if let visible = (screen ?? NSScreen.main)?.visibleFrame.size {
            s.width = min(s.width, max(visible.width, Self.minSize.width))
            s.height = min(s.height, max(visible.height, Self.minSize.height))
        }
        return s
    }

    private func saveSize() {
        guard let w = window else { return }
        settings.settingsWindowSize = w.frame.size
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = String(localized: "Grammar Settings")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        // Opens on the Space the user is on, also over a full-screen app (auxiliary: it never goes full screen
        // itself, and macOS doesn't switch away from the full-screen app to show it).
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.backgroundColor = NSColor(DS.window)
        w.delegate = self
        let host = NSHostingView(rootView: SettingsRootView(model: model, settings: settings, skills: skills))
        // The window keeps the size set below; the hosting view must not resize it to content + title bar.
        // With `[]` it also resets the window's min size to zero on its first update (and `.minSize` would add
        // the title bar to it), so `windowWillResize` holds the minimum instead.
        host.sizingOptions = []
        w.contentView = host
        // With a full-size content view the frame is the whole window (800 × 580 by default, §8), not
        // content + title bar; so the content min size is the frame min size too.
        w.contentMinSize = Self.minSize
        w.minSize = Self.minSize
        w.setFrame(NSRect(origin: w.frame.origin, size: openingSize(on: w.screen)), display: false)
        return w
    }

    /// Puts the traffic lights inside the sidebar: centers at (30, 30) from the window's top-left, 20 pt apart
    /// (the HTML's `.lights` inside the 8 pt inset and the sidebar's 12 × 10 padding). The title-bar container
    /// grows to 60 pt so the buttons stay inside it (and clickable); AppKit lays it out again on some window
    /// events, so this runs again after them.
    private func layoutTrafficLights() {
        guard let w = window, let close = w.standardWindowButton(.closeButton),
              let container = close.superview?.superview else { return }
        let height: CGFloat = 60
        var f = container.frame
        f.size.height = height
        f.origin.y = w.frame.height - height
        container.frame = f
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, type) in buttons.enumerated() {
            guard let b = w.standardWindowButton(type) else { continue }
            var r = b.frame
            r.origin.x = 30 - r.width / 2 + CGFloat(i) * 20
            r.origin.y = (height - r.height) / 2
            b.setFrameOrigin(r.origin)
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        layoutTrafficLights()
        NSApp.mainMenu = mainMenu
    }

    func windowDidResignKey(_ notification: Notification) {
        layoutTrafficLights()
        model.recording = false
        AppMenus.remove(mainMenu)
    }

    func windowDidResize(_ notification: Notification) { layoutTrafficLights() }

    /// Never smaller than `minSize`, whatever the window's own min size says at the moment.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: max(frameSize.width, Self.minSize.width), height: max(frameSize.height, Self.minSize.height))
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        layoutTrafficLights()
        saveSize()
    }

    func windowDidChangeScreen(_ notification: Notification) { layoutTrafficLights() }

    func windowWillClose(_ notification: Notification) {
        saveSize()
        model.recording = false
        model.search = ""
        AppMenus.remove(mainMenu)
        AppMenus.windowClosed(window)
        onClose?()
    }

    // MARK: Shortcut recording (§8.1 "Shortcut")

    private func recordingChanged(_ on: Bool) {
        model.actions.recordingChanged(on)
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        guard on else { return }
        // Every key goes to the recorder while it records (even ⌘W and ⌘Q): Esc cancels. For the hotkey a key
        // with ⌃ ⌥ or ⌘, or a function key, becomes the shortcut, anything else asks for a modifier; a popup key follows
        // `PopupKeyMap.problem` (Return, Tab, the arrows may stand alone).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.model.recording else { return false }
                let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
                // Esc cancels, except on the Close row, where it is a key to record (a click cancels there).
                if event.keyCode == 53, flags.isEmpty, self.model.recordingTarget != .close {
                    self.model.recording = false
                    return true
                }
                if let action = self.model.recordingTarget {
                    self.recordPopupKey(event, for: action)
                    return true
                }
                switch Shortcut.record(event) {
                case .failure(.needsModifier):
                    self.model.showToast(.info, String(localized: "Use at least one of ⌃ ⌥ ⌘, or a function key"))
                case .failure(.notAKey):
                    NSSound.beep()
                case .success(let shortcut):
                    self.model.recording = false
                    if let used = self.settings.popupKeys.action(using: shortcut) {
                        self.model.showToast(.error, String(localized: "\(shortcut.display) is already used for \(used.title)"))
                        break
                    }
                    let error = self.model.actions.applyShortcut(shortcut)
                    if let error {
                        self.model.showToast(.error, error)
                    } else {
                        self.model.showToast(.success, String(localized: "Shortcut set to \(shortcut.display)"))
                    }
                }
                return true
            }
            return handled ? nil : event
        }
    }

    /// A key pressed while a popup key records (Settings › Shortcuts › In the popup).
    private func recordPopupKey(_ event: NSEvent, for action: PopupAction) {
        guard case .success(let shortcut) = Shortcut.record(event, requireModifier: false) else {
            NSSound.beep()
            return
        }
        switch settings.popupKeys.problem(binding: shortcut, to: action, hotkey: settings.hotkey) {
        case .needsModifier:
            model.showToast(.info, String(localized: "Use ⌃, ⌥ or ⌘ with a letter, number or Space"))
            return
        case .usedBy(let other):
            model.showToast(.error, String(localized: "\(shortcut.display) is already used for \(other.title)"))
        case .usedByHotkey:
            model.showToast(.error, String(localized: "\(shortcut.display) is already used for \(String(localized: "Check text"))"))
        case nil:
            if shortcut.modifiers & Shortcut.Mod.shortcut != 0, shortcut.isSystemShortcut {
                model.showToast(.error, String(localized: "\(shortcut.display) is a macOS shortcut. Choose another one."))
            } else {
                settings.popupKeys[action] = shortcut
                Log.write("popup key: \(action.rawValue) set to \(shortcut.display)")
                model.showToast(.success, String(localized: "Shortcut set to \(shortcut.display)"))
            }
        }
        model.recording = false
    }

    // MARK: Main menu (only while Settings is key)

    private func makeMainMenu() -> NSMenu {
        let item = NSMenuItem(title: String(localized: "Settings…"), action: #selector(showSettingsAction), keyEquivalent: ",")
        item.target = self
        return AppMenus.windowMenu(settings: item, minimizes: true)
    }

    @objc private func showSettingsAction() { show() }
}
