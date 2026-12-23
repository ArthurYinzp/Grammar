import Carbon
import GrammarCore

/// The system-wide shortcuts: the check (set in Settings, default ⌃⌥G), the document panel (⌃⌥D), the snippet
/// (⌃⌥E) and the paragraph actions (⌃⌥P).
@MainActor
final class ShortcutController {
    var onCheck: (() -> Void)?
    var onPanel: (() -> Void)?
    var onSnippet: (() -> Void)?
    var onParagraph: (() -> Void)?

    private let settings: AppSettings
    private var check: HotKey?
    private var panel: HotKey?
    private var snippet: HotKey?
    private var paragraph: HotKey?

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Registers all of them. False when the system refused the check shortcut (another app has it). The others are
    /// fixed; when another app holds one it is logged and left out, and the right-click menu still does it.
    func start() -> Bool {
        let mods = UInt32(controlKey | optionKey)
        panel = HotKey(keyCode: UInt32(kVK_ANSI_D), modifiers: mods, id: 2) { [weak self] in self?.onPanel?() }
        if panel == nil { Log.write("hotkey: ⌃⌥D not registered (OSStatus \(HotKey.lastError))") }
        snippet = HotKey(keyCode: UInt32(kVK_ANSI_E), modifiers: mods, id: 3) { [weak self] in self?.onSnippet?() }
        if snippet == nil { Log.write("hotkey: ⌃⌥E not registered (OSStatus \(HotKey.lastError))") }
        paragraph = HotKey(keyCode: UInt32(kVK_ANSI_P), modifiers: mods, id: 4) { [weak self] in self?.onParagraph?() }
        if paragraph == nil { Log.write("hotkey: ⌃⌥P not registered (OSStatus \(HotKey.lastError))") }
        return registerCheck()
    }

    /// Registers `settings.hotkey`. False when the system refused it.
    @discardableResult
    private func registerCheck() -> Bool {
        check = nil
        check = HotKey(settings.hotkey) { [weak self] in self?.onCheck?() }
        if check == nil {
            Log.write("hotkey: \(settings.hotkey.display) not registered (OSStatus \(HotKey.lastError))")
        }
        return check != nil
    }

    /// The recorder in Settings is listening: the current hotkey is off, so pressing it records it again.
    func recording(_ on: Bool) {
        if on {
            check = nil
        } else if check == nil {
            registerCheck()
        }
    }

    /// A shortcut recorded in Settings. Registers it in place of the current one; on failure the current
    /// one stays. Returns an error message, or nil.
    func apply(_ s: Shortcut) -> String? {
        if s == settings.hotkey { return nil }
        if s.isSystemShortcut { return String(localized: "\(s.display) is a macOS shortcut. Choose another one.") }
        check = nil
        if let new = HotKey(s, handler: { [weak self] in self?.onCheck?() }) {
            check = new
            settings.hotkey = s
            Log.write("hotkey: set to \(s.display)")
            return nil
        }
        Log.write("hotkey: \(s.display) refused (OSStatus \(HotKey.lastError))")
        registerCheck()
        return String(localized: "That shortcut is taken by another app")
    }
}
