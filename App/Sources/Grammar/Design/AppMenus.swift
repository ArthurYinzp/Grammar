import AppKit

/// Shared by the app's own titled windows (Settings, Welcome, What's new).
@MainActor
enum AppMenus {
    /// A small main menu for a window of this accessory app: Quit, the Edit keys and ⌘W. `settings` is an item above
    /// Quit; `minimizes` adds ⌘M.
    static func windowMenu(settings: NSMenuItem? = nil, minimizes: Bool = false) -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let app = NSMenu(title: "Grammar")
        if let settings {
            app.addItem(settings)
            app.addItem(.separator())
        }
        app.addItem(NSMenuItem(title: String(localized: "Quit Grammar"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = app
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(NSMenuItem(title: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: String(localized: "Window"))
        window.addItem(NSMenuItem(title: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        if minimizes {
            window.addItem(NSMenuItem(title: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        }
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }

    /// The window with `menu` lost the keyboard or closed: the popups' keys stay untouched without a main menu.
    static func remove(_ menu: NSMenu) {
        if NSApp.mainMenu === menu { NSApp.mainMenu = nil }
    }

    /// One of the app's titled windows is closing: the app goes back to a menu-bar-only accessory app (no Dock
    /// icon) unless another of its titled windows is still open.
    static func windowClosed(_ closing: NSWindow?) {
        let others = NSApp.windows.contains { w in
            w !== closing && w.isVisible && !(w is NSPanel) && w.styleMask.contains(.titled)
        }
        if !others, NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }
}
