import AppKit
import Combine
import GrammarCore
import SwiftUI

/// The onboarding window: 680 × 600, full-size content, transparent title bar, close button only. Like
/// Settings, the app is a regular app (Dock icon, can take focus) while it's open.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let model: OnboardingModel
    /// The window closed. True when the user closed it (Finish, the close button, ⌘W); false when the app quit
    /// with it open, which must not count as onboarding done.
    var onClose: ((_ byUser: Bool) -> Void)?
    private var closingByUser = false

    private let settings: AppSettings
    private var window: NSWindow?
    private lazy var mainMenu = AppMenus.windowMenu()

    init(model: OnboardingModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        super.init()
    }

    var isVisible: Bool { window?.isVisible == true }
    var windowNumber: Int { window?.windowNumber ?? -1 }
    #if DEBUG
    var debugWindow: NSWindow? { window }
    #endif

    func show(activate: Bool = true) {
        let w = window ?? makeWindow()
        window = w
        if !w.isVisible { w.center() }
        if activate {
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            w.orderFrontRegardless()
        }
    }

    /// Access was just allowed while the user is in System Settings: bring the window back, so the next step
    /// is right there. macOS may refuse to activate a background app; the window still comes to the front.
    func bringForward() {
        guard let w = window, w.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.orderFrontRegardless()
        w.makeKey()
    }

    func close() { window?.performClose(nil) }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: OnboardingRootView.size),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = String(localized: "Welcome to Grammar")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = true
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.backgroundColor = NSColor(DS.window)
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        w.delegate = self
        let host = NSHostingView(rootView: OnboardingRootView(model: model, settings: settings))
        host.sizingOptions = []
        w.contentView = host
        w.setFrame(NSRect(origin: w.frame.origin, size: OnboardingRootView.size), display: false)
        return w
    }

    func windowDidBecomeKey(_ notification: Notification) { NSApp.mainMenu = mainMenu }

    func windowDidResignKey(_ notification: Notification) {
        AppMenus.remove(mainMenu)
    }

    /// Asked for the close button, ⌘W and `performClose` (Finish), not when the app quits.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closingByUser = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        AppMenus.remove(mainMenu)
        AppMenus.windowClosed(window)
        let byUser = closingByUser
        closingByUser = false
        onClose?(byUser)
    }
}
