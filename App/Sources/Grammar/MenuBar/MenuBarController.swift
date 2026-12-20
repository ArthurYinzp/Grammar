import AppKit
import Combine
import GrammarCore

/// The menu-bar icon with its two ways in: left-click opens the popover (design_code.md §7), right-click the menu
/// (§6). Shows the state of the models, the front app and the running check; everything it starts goes out through
/// `Actions`.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    struct Actions {
        var check: () -> Void
        var documentPanel: () -> Void
        var expandSnippet: () -> Void
        var paragraphActions: () -> Void
        var settings: (SettingsPane?) -> Void
        var welcome: () -> Void
        var whatsNew: () -> Void
        var update: () -> Void
        var grantAccess: () -> Void
    }

    private let settings: AppSettings
    private let models: ModelController
    private let updates: UpdateController
    private let workspace: WorkspaceMonitor
    private let actions: Actions

    private let popover: PopoverPanel
    private let icon: StatusItem
    private let statusLine = NSMenuItem(title: String(localized: "Starting…"), action: nil, keyEquivalent: "")
    private let permissionItem: NSMenuItem
    private let checkItem: NSMenuItem
    private let wakeOllamaItem: NSMenuItem
    private var isChecking = false
    private var observers: Set<AnyCancellable> = []

    init(settings: AppSettings, models: ModelController, updates: UpdateController, workspace: WorkspaceMonitor,
         actions: Actions) {
        self.settings = settings
        self.models = models
        self.updates = updates
        self.workspace = workspace
        self.actions = actions
        popover = PopoverPanel(settings: settings)
        permissionItem = NSMenuItem(title: String(localized: "Grant Accessibility Permission…"), action: #selector(grantAccess), keyEquivalent: "")
        checkItem = NSMenuItem(title: String(localized: "Proofread Focused Field"), action: #selector(check), keyEquivalent: "")
        wakeOllamaItem = NSMenuItem(title: String(localized: "Wake Ollama"), action: #selector(wakeOllama), keyEquivalent: "")
        icon = StatusItem(menu: NSMenu())
        super.init()
        buildMenu(icon.menu)
        connect()
    }

    var isPopoverVisible: Bool { popover.isVisible }

    func hidePopover(animated: Bool = true) { popover.hide(animated: animated) }

    // MARK: Setup

    private func buildMenu(_ menu: NSMenu) {
        menu.delegate = self
        menu.autoenablesItems = false  // `refresh` decides when Wake Ollama can be used
        statusLine.isEnabled = false
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(checkItem)
        menu.addItem(wakeOllamaItem)
        menu.addItem(permissionItem)
        menu.addItem(.separator())
        add(String(localized: "Document Panel (⌃⌥D)"), #selector(documentPanel))
        add(String(localized: "Paragraph Actions (⌃⌥P)"), #selector(paragraphActions))
        add(String(localized: "Expand Snippet (⌃⌥E)"), #selector(expandSnippet))
        add(String(localized: "Settings…"), #selector(showSettings), key: ",")
        add(String(localized: "Welcome Guide…"), #selector(showWelcome))
        add(String(localized: "What’s New…"), #selector(showWhatsNew))
        if updates.isEnabled { add(UpdateText.checkNow, #selector(checkForUpdates)) }
        menu.addItem(.separator())
        add(String(localized: "Show Grammar Log"), #selector(showLog))
        #if DEBUG
        menu.addItem(NSMenuItem(title: "Component Gallery (Debug)", action: #selector(showGallery), keyEquivalent: ""))
        #endif
        menu.addItem(.separator())
        for item in menu.items where item.action != nil { item.target = self }
        add(String(localized: "Quit Grammar"), #selector(NSApplication.terminate(_:)), key: "q")
    }

    private func connect() {
        icon.isVisible = settings.showInMenuBar
        icon.onLeftClick = { [weak self] in self?.togglePopover() }
        icon.onMenuWillOpen = { [weak self] in self?.popover.hide(animated: false) }
        popover.onHide = { [weak self] in self?.icon.isOpen = false }
        popover.setActions(PopoverActions(
            check: { [weak self] in self?.check() },
            openSettings: { [weak self] in self?.actions.settings(nil) },
            openGeneral: { [weak self] in self?.actions.settings(.general) },
            openModels: { [weak self] in self?.actions.settings(.models) },
            wakeOllama: { [weak self] in self?.models.wakeOllama() },
            refreshOllama: { [weak self] in self?.models.refreshOllamaStatus() },
            showUpdate: { [weak self] in self?.actions.update() },
            quit: { NSApp.terminate(nil) }))
        // `@Published` sends before the new value is stored: act on the next pass.
        settings.$showInMenuBar.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.popover.hide(animated: false)
                self.icon.isVisible = self.settings.showInMenuBar
            }
            .store(in: &observers)
        // The check item's key equivalent and the popover keycap follow the shortcut set in Settings.
        settings.$hotkey.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateShortcut() }
            .store(in: &observers)
        // A version found by the daily check shows as a dot on the icon and a row in the popover; nothing opens by
        // itself while another app is in use.
        if updates.isEnabled {
            updates.$needsAttention.receive(on: DispatchQueue.main)
                .sink { [weak self] on in self?.icon.hasUpdate = on }
                .store(in: &observers)
        }
    }

    private func updateShortcut() {
        let key = settings.hotkey.menuKeyEquivalent
        checkItem.keyEquivalent = key?.key ?? ""
        if let key { checkItem.keyEquivalentModifierMask = key.modifiers }
        refresh()
    }

    // MARK: Menu items

    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }

    /// Lets the menu or popover close and the keyboard return to the previous app first.
    @objc private func check() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.actions.check() }
    }

    /// The menu brought Grammar forward: these read the app the user was in.
    @objc private func documentPanel() { inTargetApp(actions.documentPanel) }
    @objc private func paragraphActions() { inTargetApp(actions.paragraphActions) }
    @objc private func expandSnippet() { inTargetApp(actions.expandSnippet) }

    private func inTargetApp(_ action: @escaping () -> Void) {
        workspace.activateTarget()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { action() }
    }

    // Windows open after the menu has closed.
    @objc private func showSettings() { DispatchQueue.main.async { self.actions.settings(nil) } }
    @objc private func showWelcome() { DispatchQueue.main.async { self.actions.welcome() } }
    @objc private func showWhatsNew() { DispatchQueue.main.async { self.actions.whatsNew() } }
    @objc private func checkForUpdates() { DispatchQueue.main.async { self.actions.update() } }
    @objc private func grantAccess() { actions.grantAccess() }
    @objc private func wakeOllama() { models.wakeOllama() }

    #if DEBUG
    @objc private func showGallery() { DesignGallery.show(activate: true) }
    #endif

    @objc private func showLog() {
        if !FileManager.default.fileExists(atPath: Log.url.path) { Log.write("log created") }
        // With logging off there may be no file: show the folder instead.
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: Log.url.path) ? Log.url : Log.url.deletingLastPathComponent())
    }

    // MARK: Popover (§7)

    private func togglePopover() {
        if popover.isVisible {
            popover.hide()
            return
        }
        guard let frame = icon.screenFrame else { return }
        refresh()
        models.refreshBalance(ifStale: true)
        if settings.ollamaEnabled { models.refreshOllamaStatus(ifStale: true) }
        popover.show(under: frame, screen: icon.screen)
        icon.isOpen = true
    }

    // MARK: State

    /// Pulses the icon (`menuPulse`, with the brand dot) while a check runs (§6), with its progress as the tooltip.
    func setChecking(_ on: Bool, status: String?) {
        icon.setToolTip(on ? status : nil)
        icon.isChecking = on
        guard isChecking != on else { return }
        isChecking = on
        refreshPopover()
    }

    /// The menu's status line, the popover and the icon, from what the models and the front app are now.
    func refresh() {
        permissionItem.isHidden = AX.isTrusted(prompt: false)
        wakeOllamaItem.isHidden = !settings.ollamaEnabled
        wakeOllamaItem.isEnabled = settings.ollamaEnabled && models.ollamaClient() != nil && !models.ollamaStatus.isWaking
        let hotkey = settings.hotkey.display
        let deepSeekActive = models.hasDeepSeek && settings.onlineChecksEnabled
        if models.usingOllama {
            statusLine.title = String(localized: "Ready · Ollama (\(models.effectiveOllamaModel)) · \(hotkey)")
        } else if models.usingApple {
            statusLine.title = deepSeekActive
                ? String(localized: "Ready · \(AppleModel.displayName) + DeepSeek · \(hotkey)")
                : String(localized: "Ready · \(AppleModel.displayName) · \(hotkey)")
        } else if models.usingCloud {
            statusLine.title = String(localized: "Ready · \(settings.cloudModel.name) via DeepSeek · \(hotkey)")
        } else {
            statusLine.title = String(localized: "\(AppleIntelligence.shortStatus(models.apple)) · configure Ollama or DeepSeek in Settings › Models")
        }
        refreshPopover()
    }

    /// The popover's live state (§7.1, §7.3, §7.4) and the status item's paused dot (§6).
    private func refreshPopover() {
        let app = workspace.targetApp.flatMap { $0.isTerminated ? nil : $0 }
        let paused = settings.isPaused(app?.bundleIdentifier)
        let appName = app?.localizedName ?? String(localized: "this app")
        let p = popover.model
        let hasKey = models.hasDeepSeek
        let deepSeekActive = hasKey && settings.onlineChecksEnabled
        let m = settings.cloudModel
        let name: String
        if models.usingOllama {
            name = "Ollama (\(models.effectiveOllamaModel))"
        } else if models.usingApple {
            name = deepSeekActive ? "\(AppleModel.displayName) + DeepSeek" : AppleModel.displayName
        } else {
            name = models.usingCloud ? m.name : AppleModel.displayName
        }
        let status: PopoverStatus
        if case .unusable = models.choice {
            status = PopoverStatus(kind: .error, text: AppleIntelligence.shortStatus(models.apple))
        } else if paused {
            status = PopoverStatus(kind: .paused, text: String(localized: "Paused in \(appName)"))
        } else if isChecking {
            status = PopoverStatus(kind: .busy, text: String(localized: "Checking…"))
        } else {
            status = PopoverStatus(kind: .ready, text: String(localized: "Ready"))
        }
        if p.status != status { p.status = status }
        let id = models.usingOllama ? "ollama" : (models.usingCloud ? "deepseek" : AppleIntelligence.id)
        if p.modelID != id { p.modelID = id }
        if p.modelName != name { p.modelName = name }
        var balance: String?
        var low = false
        if hasKey, case .loaded(let b, _) = models.balance { balance = b.display; low = !b.isAvailable }
        if p.balance != balance { p.balance = balance }
        if p.balanceLow != low { p.balanceLow = low }
        if p.appBundleID != app?.bundleIdentifier { p.appBundleID = app?.bundleIdentifier }
        if p.appName != app?.localizedName { p.appName = app?.localizedName }
        if p.hotkey != settings.hotkey.display { p.hotkey = settings.hotkey.display }
        if p.ollamaEnabled != settings.ollamaEnabled { p.ollamaEnabled = settings.ollamaEnabled }
        let os = models.ollamaStatus
        if p.ollamaOnline != os.isOnline { p.ollamaOnline = os.isOnline }
        if p.ollamaLoaded != os.isModelLoaded { p.ollamaLoaded = os.isModelLoaded }
        if p.ollamaWaking != os.isWaking { p.ollamaWaking = os.isWaking }
        let summary: String
        if os.isWaking {
            summary = String(localized: "Waking model…")
        } else if models.ollamaClient() == nil {
            summary = String(localized: "Invalid server URL")
        } else if os.isOnline {
            let state = os.isModelLoaded ? String(localized: "Loaded") : String(localized: "Unloaded")
            let latency = os.latencyMs.map { " · \($0) ms" } ?? ""
            summary = "\(models.effectiveOllamaModel) · \(state)\(latency)"
        } else if let err = os.errorMessage {
            summary = err
        } else if let at = os.checkedAt {
            summary = String(localized: "Offline · \(at.formatted(date: .omitted, time: .shortened))")
        } else {
            summary = String(localized: "Not checked yet")
        }
        if p.ollamaSummary != summary { p.ollamaSummary = summary }
        if !AX.isTrusted(prompt: false) {
            let s = PopoverStatus(kind: .error, text: String(localized: "Needs Accessibility access · right-click the icon"))
            if p.status != s { p.status = s }
        }
        // The icon's paused dot is for the frontmost app only (not Grammar's own windows).
        let front = NSWorkspace.shared.frontmostApplication
        icon.isPaused = front?.processIdentifier != getpid() && settings.isPaused(front?.bundleIdentifier)
    }
}
