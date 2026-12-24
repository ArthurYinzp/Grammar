import AppKit
import Combine
import GrammarCore

/// Puts the app together and passes lifecycle events on: every controller is made here, gets what it needs through
/// `init`, and reports back through closures connected in `connect()`. No controller knows this type, and no feature
/// logic lives here.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    /// Updates (official builds only; `isEnabled` is false in a build from source).
    private let updates = UpdateController()
    private let workspace = WorkspaceMonitor()
    private let access = AccessibilityAccess()
    private let shortcuts: ShortcutController
    private let models: ModelController
    private let messages: MessagePresenter
    private let skills: SkillsStore
    private let surfaceHub: ActiveSurfaceHub

    // The check flow: what a check is made of → hotkey and automatic check → the review.
    private let checks: ChecksController
    private let review: ReviewController
    private let coordinator: CheckCoordinator
    private let automatic: AutomaticCheck
    private let insights: InsightsController
    private let snippets: SnippetExpander
    private let paragraphs: ParagraphActionsController
    private let gutter: ParagraphGutterController

    // Made once launched: they create windows and the menu-bar icon.
    private var menuBar: MenuBarController!
    private var settingsWindow: SettingsController!
    private var onboarding: OnboardingController!
    private let whatsNew: WhatsNewController

    private var observers: Set<AnyCancellable> = []
    private let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    /// Launched by the system at login (no Settings window then, even with the icon hidden).
    private var launchedAtLogin = false

    override init() {
        let settings = settings, updates = updates, workspace = workspace
        let skills = SkillsStore()
        settings.keepRulesMuted(renamed: skills.renamedRules)
        self.skills = skills
        shortcuts = ShortcutController(settings: settings)
        models = ModelController(settings: settings)
        messages = MessagePresenter(settings: settings)
        let surfaceHub = ActiveSurfaceHub(settings: settings)
        self.surfaceHub = surfaceHub
        checks = ChecksController(settings: settings, models: models, messages: messages, targetBundle: {
            (workspace.targetApp ?? NSWorkspace.shared.frontmostApplication)?.bundleIdentifier
        }, skills: skills)
        review = ReviewController(settings: settings, messages: messages, checks: checks,
                                  surfaceHub: surfaceHub, updateBadge: { updates.popupBadge() })
        coordinator = CheckCoordinator(settings: settings, models: models, checks: checks, messages: messages, review: review)
        automatic = AutomaticCheck(settings: settings, models: models, checks: checks, messages: messages, review: review,
                                   surfaceHub: surfaceHub)
        insights = InsightsController(settings: settings, models: models, messages: messages, skills: skills,
                                      surfaceHub: surfaceHub)
        snippets = SnippetExpander(settings: settings, messages: messages)
        let models = models
        let paragraphs = ParagraphActionsController(settings: settings, messages: messages,
                                                    registry: .make(levels: .bundled, isWord: { await SpellingDictionary.knows($0) }),
                                                    client: { models.onDemandClient() },
                                                    providerName: { models.onDemandProviderName },
                                                    modelName: { models.remoteModelName })
        self.paragraphs = paragraphs
        gutter = ParagraphGutterController(settings: settings, messages: messages,
                                           menu: .init(isOpen: { paragraphs.isOpen },
                                                       open: { paragraphs.open($0) },
                                                       close: { paragraphs.close() }),
                                           surfaceHub: surfaceHub)
        whatsNew = WhatsNewController(settings: settings, messages: messages)
        super.init()
        settings.applyAppearanceGlobals()
    }

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A login item is opened with `keyAELaunchedAsLogInItem` in the open-application event.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        APIKeyStore.removeRetiredKeys()
        Log.dropOldLines()
        makeInterface()
        connect()
        quitOnSigterm()

        workspace.start()
        models.start()
        if !shortcuts.start() { sayShortcutTaken() }
        // First launch: the onboarding window explains Apple Intelligence and DeepSeek, saves a DeepSeek key,
        // and asks for Accessibility.
        let firstRun = !settings.onboardingDone
        if !firstRun { _ = AccessibilityAccess.isTrusted(prompt: true) }
        Log.write("start: accessibility \(AccessibilityAccess.isTrusted(prompt: false) ? "trusted" : "missing"), "
            + "onboarding \(firstRun ? "first-run" : "done"), online \(settings.onlineChecksEnabled ? "on" : "off")")
        access.watch()
        automatic.update()
        gutter.update()
        if updates.isEnabled {
            updates.isBusy = { [weak self] in self?.inUse ?? true }
            updates.start()
        }
        refreshStatus()

        // Reopened by the updater: as quiet as a launch at login.
        let afterUpdate = UpdateController.consumeRelaunch()
        if firstRun {
            onboarding.show()
        } else if !settings.showInMenuBar, !launchedAtLogin, !afterUpdate {
            // With the icon hidden there is no other way in: a launch by hand opens Settings.
            settingsWindow.show()
        }
        // Once everything else is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.whatsNew.showIfDue() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Clipboard.shared.restoreNow()
        Log.flush()
    }

    /// Opening the app again (Finder, Launchpad, `open`) shows Settings, the way back when the menu-bar
    /// icon is hidden (§8.1).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !settings.onboardingDone || onboarding.isVisible { onboarding.show() } else { settingsWindow.show() }
        return false
    }

    // MARK: Wiring

    private func makeInterface() {
        settingsWindow = SettingsController(settings: settings, models: models, shortcuts: shortcuts, skills: skills, updates: updates,
                                            actions: .init(
            showWelcome: { [weak self] in self?.onboarding.show() },
            showChangelog: { [weak self] in self?.whatsNew.showChangelog() },
            showUpdate: { [weak self] in self?.updates.showUpdate() },
            clearScreen: { [weak self] in self?.clearScreen() },
            willRemoveKey: { [weak self] in self?.stopChecking() },
            closed: { [weak self] in self?.workspace.activateTarget() }))
        onboarding = OnboardingController(settings: settings, models: models, updates: updates, actions: .init(
            grantAccess: { [weak self] in self?.access.request() },
            openSettings: { [weak self] pane in self?.settingsWindow.show(pane: pane) },
            clearScreen: { [weak self] in self?.clearScreen() },
            closed: { [weak self] in
                guard self?.workspace.targetApp?.bundleIdentifier != "com.apple.systempreferences" else { return }
                self?.workspace.activateTarget()
            }))
        var menuActions = MenuBarController.Actions(
            check: { [weak self] in self?.coordinator.check() },
            documentPanel: { [weak self] in self?.insights.toggle() },
            expandSnippet: { [weak self] in self?.snippets.expand() },
            paragraphActions: { [weak self] in self?.gutter.openAtCaret() },
            settings: { [weak self] pane in self?.settingsWindow.show(pane: pane) },
            welcome: { [weak self] in self?.onboarding.show() },
            whatsNew: { [weak self] in self?.whatsNew.showCurrent() },
            update: { [weak self] in self?.showUpdate() },
            grantAccess: { [weak self] in self?.access.request() })
        #if DEBUG
        menuActions.showGallery = { DesignGallery.show(activate: true) }
        #endif
        menuBar = MenuBarController(settings: settings, models: models, updates: updates, workspace: workspace,
                                    actions: menuActions)
    }

    private func connect() {
        // The check flow.
        coordinator.willStart = { [weak self] in
            self?.menuBar.hidePopover(animated: false)
            self?.automatic.stop()  // the hotkey check replaces a pending automatic one
            self?.paragraphs.close()
        }
        coordinator.onChecking = { [weak self] on, status in self?.menuBar.setChecking(on, status: status) }
        coordinator.onFieldChanged = { [weak self] in self?.automatic.resume() ?? false }
        automatic.hotkeyCheckRuns = { [weak self] in self?.coordinator.isRunning ?? false }
        automatic.onAppLearned = { [weak self] in self?.appModesChanged() }
        review.onDismissed = { [weak self] surface in self?.automatic.mute(surface) }
        review.onAutomaticEnded = { [weak self] in _ = self?.automatic.resume() }
        review.onUpdate = { [weak self] in self?.showUpdate() }
        shortcuts.onCheck = { [weak self] in self?.coordinator.check() }
        shortcuts.onPanel = { [weak self] in self?.insights.toggle() }
        shortcuts.onSnippet = { [weak self] in self?.snippets.expand() }
        shortcuts.onParagraph = { [weak self] in self?.gutter.openAtCaret() }
        // One popup at a time: the review's card goes, its underlines stay (an island review ends).
        paragraphs.willOpen = { [weak self] in
            guard let self else { return }
            self.menuBar.hidePopover(animated: false)
            if self.review.session?.island == true { self.review.cancel() } else if self.review.isShowingPopup { self.review.closeCard() }
        }
        insights.onOpenModels = { [weak self] in self?.settingsWindow.show(pane: .models) }
        paragraphs.onOpenModels = { [weak self] in self?.settingsWindow.show(pane: .models) }
        paragraphs.onClose = { [weak self] in self?.gutter.refresh(after: 0.1) }
        paragraphs.onReplaced = { [weak self] pid, element, surface, expectedText in
            self?.surfaceHub.noteOwnWrite(pid: pid, element: element, surface: surface, expectedText: expectedText)
        }

        messages.onGrantAccess = { [weak self] in self?.access.request() }
        messages.onAccessMissing = { [weak self] in self?.access.watch() }
        messages.onOpenSettings = { [weak self] pane in self?.settingsWindow.show(pane: pane) }

        models.onChange = { [weak self] in self?.refreshStatus() }
        models.onReady = { [weak self] in _ = self?.automatic.resume() }
        access.onAllowed = { [weak self] in
            self?.surfaceHub.retarget()
            self?.refreshStatus()
            self?.onboarding.accessAllowed()
        }

        // Another app coming to the front ends the review (the fixes refer to a field the user left) and
        // closes the popover; the paused icon follows the new frontmost app. Apple Intelligence may have been turned
        // on or off in the app the user comes from.
        workspace.onActivate = { [weak self] app in
            guard let self else { return }
            self.menuBar.hidePopover()
            self.models.appActivated()
            Log.dropOldLines()
            self.menuBar.refresh()
            self.paragraphs.appActivated(app.processIdentifier)
            self.gutter.refresh()
            self.insights.aiHighlights.appActivated()
            if let s = self.review.session, app.processIdentifier != s.snapshot.pid { self.review.cancel() }
        }
        workspace.onSpaceChange = { [weak self] in
            self?.menuBar.hidePopover(animated: false)
            self?.coordinator.spaceChanged()
            self?.review.spaceChanged()
            self?.insights.aiHighlights.spaceChanged()
            self?.paragraphs.close()
            self?.gutter.refresh(after: 0.3, freshSnapshot: true)
        }
        workspace.onScreensChange = { [weak self] in
            self?.menuBar.hidePopover(animated: false)
            self?.review.screensChanged()
            self?.paragraphs.close()
            self?.gutter.refresh(after: 0.3, freshSnapshot: true)
        }

        // Settings that change what runs. `@Published` sends before the new value is stored: act on the next pass.
        func on<T>(_ p: Published<T>.Publisher, _ act: @escaping (AppDelegate) -> Void) {
            p.dropFirst().receive(on: DispatchQueue.main)
                .sink { [weak self] _ in if let self { act(self) } }
                .store(in: &observers)
        }
        on(settings.$underlineAsYouType) { $0.automatic.update() }
        on(settings.$paragraphBar) { $0.gutter.update() }
        on(settings.$appModes) { $0.appModesChanged() }
        // Writing and model settings: stop stale remote tasks, sync live reviews & document panel, and refresh idle automatic checks.
        func refreshChecks(_ app: AppDelegate, cancelRemote: Bool = false) {
            app.automatic.stop()
            app.checks.resetForSettingsChange()
            app.review.settingsChanged()
            app.insights.resetForSettingsChange(cancelRemote: cancelRemote)
            app.refreshStatus()
            if app.review.session == nil { app.automatic.resume() }
        }
        on(settings.$cloudModelIDs) { refreshChecks($0, cancelRemote: true) }
        // Appearance & popup-key globals stay bound here rather than inside `AppSettings.init`/`didSet`,
        // keeping isolated test `AppSettings(defaults:)` instances free of process-wide UI side effects.
        on(settings.$popupKeys) { $0.settings.applyAppearanceGlobals() }
        on(settings.$colorTone) { $0.settings.applyAppearanceGlobals(notifyUnderline: true) }
        on(settings.$popupOpacity) { $0.settings.applyAppearanceGlobals() }
        on(settings.$underlineCurve) { $0.settings.applyAppearanceGlobals(notifyUnderline: true) }
        on(settings.$englishVariant) {
            $0.models.prewarm()
            refreshChecks($0)
        }
        settings.writingConfigDidChange
            .sink { [weak self] in if let self { refreshChecks(self) } }
            .store(in: &observers)
    }

    // MARK: Events that concern several controllers

    /// The models' state changed: everything that shows it.
    private func refreshStatus() {
        menuBar.refresh()
        onboarding.refresh()
        settingsWindow.refresh()
        insights.syncLLMInfo()
    }

    /// An app's mode changed (Settings › Apps, popover › Pause in {App}, §7.3, or learned).
    private func appModesChanged() {
        automatic.retarget()  // a pending check in an app that was just paused must not reach the model
        if let s = review.session {
            let id = s.snapshot.bundleID
            // Off ends any review; Manual ends an automatic one (it only follows apps that allow it).
            if settings.appMode(id) == .off || (s.auto && !settings.autoCheckAllowed(id)) { review.cancel() }
        }
        menuBar.refresh()
    }

    private func stopChecking() {
        automatic.stop()
        checks.resetForSettingsChange()
        insights.resetForSettingsChange(cancelRemote: true)
        paragraphs.close()
        if review.session != nil || coordinator.isRunning { coordinator.cancel() }
    }

    /// One of Grammar's windows is about to open: the popover, a review and messages float above it and go first.
    private func clearScreen() {
        menuBar.hidePopover(animated: false)
        stopChecking()
        messages.clear()
    }

    /// Sparkle's update window, in front.
    private func showUpdate() {
        clearScreen()
        updates.showUpdate()
    }

    /// Something of Grammar's is in use: no automatic install (it quits and reopens the app).
    private var inUse: Bool {
        coordinator.isRunning || review.session != nil || review.isShowingPopup || messages.isVisible
            || menuBar.isPopoverVisible || onboarding.isVisible || whatsNew.isVisible || settingsWindow.isVisible
            || insights.isVisible || paragraphs.isOpen || !settings.onboardingDone
    }

    private func sayShortcutTaken() {
        let shortcut = settings.hotkey.display
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.messages.toast(.warning, String(localized: "\(shortcut) is taken by another app"), opens: .shortcuts, duration: 8)
        }
    }

    /// `kill`/`pkill` (e.g. Scripts/make-app.sh --install) should quit cleanly.
    private func quitOnSigterm() {
        signal(SIGTERM, SIG_IGN)
        sigterm.setEventHandler { NSApp.terminate(nil) }
        sigterm.resume()
    }
}
