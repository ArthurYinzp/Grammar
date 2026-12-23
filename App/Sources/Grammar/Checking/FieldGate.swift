import AppKit
import GrammarCore

/// From "the user asked for something" (a shortcut, a menu item) to the focused field: Grammar must be on in the app in
/// front, the Accessibility permission given and the field readable. Says why when it isn't.
@MainActor
struct FieldGate {
    /// What the user is told when Grammar is off in the app in front.
    enum OffNotice { case none, short, explained }

    let settings: AppSettings
    let messages: MessagePresenter

    /// The app in front when it may be read. Nil without a message when that is Grammar itself.
    func frontApp(whenOff notice: OffNotice) -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        // Off in this app (Settings › Apps, §5.8, or popover › Pause in {App}): nothing is read.
        if let front, settings.appMode(front.bundleIdentifier) == .off {
            sayOff(in: front, notice)
            return nil
        }
        guard AccessibilityAccess.isTrusted(prompt: false) else {
            messages.showAccessibilityMissing()
            return nil
        }
        return front
    }

    /// The focused field of `app`, or nil after a message. Nil without one when the user went on to something else
    /// while the app was getting its text ready.
    func read(_ app: NSRunningApplication) async -> FieldSnapshot? {
        do {
            return try await FieldReader.snapshot(pid: app.processIdentifier)
        } catch is CancellationError {
            return nil
        } catch {
            messages.showSnapshotError(error, appName: app.localizedName)
            return nil
        }
    }

    private func sayOff(in app: NSRunningApplication, _ notice: OffNotice) {
        let name = app.localizedName ?? String(localized: "this app")
        switch notice {
        case .none:
            break
        case .short:
            messages.toast(.info, String(localized: "Grammar is off in \(name)."), near: nil)
        case .explained:
            if settings.isOffByDefault(app.bundleIdentifier), let category = AppRules.category(of: app.bundleIdentifier) {
                // A password manager or remote desktop on the built-in list.
                messages.toast(.info, String(localized: "Grammar is off in \(name)."),
                               detail: String(localized: "\(category.pluralTitle) are skipped · turn it on in Settings › Apps"), near: nil)
            } else {
                messages.toast(.info, String(localized: "Grammar is paused in \(name)."),
                               detail: String(localized: "Turn it back on in the menu-bar popover or Settings › Apps"), near: nil)
            }
        }
    }
}
