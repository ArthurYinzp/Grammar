import AppKit
import ApplicationServices

enum MenuPaste {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var items: [pid_t: AXUIElement] = [:]
    nonisolated(unsafe) private static var menuFirst: Set<pid_t> = []
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    static func prefersMenu(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return menuFirst.contains(pid)
    }

    static func learn(pid: pid_t) {
        lock.lock()
        menuFirst.insert(pid)
        lock.unlock()
        watchQuits()
    }

    static func forget(pid: pid_t) {
        lock.lock()
        menuFirst.remove(pid)
        lock.unlock()
    }

    /// The Paste item, cached per process and checked again before use (apps rebuild their menus).
    static func item(pid: pid_t) -> AXUIElement? {
        lock.lock()
        let cached = items[pid]
        lock.unlock()
        if let cached, isPaste(cached) { return cached }
        guard let found = find(pid: pid) else { return nil }
        lock.lock()
        items[pid] = found
        lock.unlock()
        watchQuits()
        return found
    }

    private static func find(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)  // a hung app costs a second per call, not the default six
        guard let barRef = AX.copy(app, kAXMenuBarAttribute), CFGetTypeID(barRef) == AXUIElementGetTypeID() else { return nil }
        let bar = barRef as! AXUIElement
        // Menu bar items → their menu → the menu's items. The Edit menu usually comes second or third.
        for top in children(bar) {
            KeyGuard.shared.touch()  // a big menu bar takes a while; the apply is alive
            for menu in children(top) {
                for item in children(menu) where isPaste(item) { return item }
            }
        }
        return nil
    }

    /// ⌘V with no other modifier (`AXMenuItemCmdModifiers` 0 = ⌘ alone): Paste, never "Paste and Match Style".
    private static func isPaste(_ item: AXUIElement) -> Bool {
        guard AX.string(item, kAXMenuItemCmdCharAttribute)?.uppercased() == "V" else { return false }
        let mods = (AX.copy(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? 0
        return mods == 0
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        AX.copy(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func watchQuits() {
        lock.lock()
        defer { lock.unlock() }
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            lock.lock()
            items[app.processIdentifier] = nil
            menuFirst.remove(app.processIdentifier)
            lock.unlock()
        }
    }
}

/// Field kinds that ignore the Accessibility write and take only the paste (`PasteOnlyFields` in Core), learned
/// while Grammar runs so the 1 s wait for the Accessibility write is paid once per kind, not on every Apply.
/// A process that quits is forgotten.
