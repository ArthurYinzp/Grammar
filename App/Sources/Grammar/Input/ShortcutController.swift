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

    /// The features whose shortcut another app holds (Settings › Shortcuts shows them; the right-click menu still does
    /// them).
    var taken: Set<Feature> {
        var out = Set<Feature>()
        if check == nil, !isRecording { out.insert(.check) }
        if panel == nil { out.insert(.document) }
        if snippet == nil { out.insert(.snippets) }
        if paragraph == nil { out.insert(.rewrite) }
        return out
    }
    private var isRecording = false

    /// Registers all of them. False when the system refused the check shortcut (another app has it). The others are
    /// fixed.
    func start() -> Bool {
        registerFixed()
        return registerCheck()
    }

    /// Tries those another app held again: it may have let go of them.
    func retryTaken() {
        registerFixed()
        if check == nil, !isRecording { registerCheck() }
    }

    private func registerFixed() {
        let mods = UInt32(controlKey | optionKey)
        func register(_ key: Int, id: UInt32, _ name: String, _ act: @escaping @MainActor () -> Void) -> HotKey? {
            let hotKey = HotKey(keyCode: UInt32(key), modifiers: mods, id: id, handler: act)
            if hotKey == nil { Log.write("hotkey: \(name) not registered (OSStatus \(HotKey.lastError))") }
            return hotKey
        }
        if panel == nil { panel = register(kVK_ANSI_D, id: 2, "⌃⌥D") { [weak self] in self?.onPanel?() } }
        if snippet == nil { snippet = register(kVK_ANSI_E, id: 3, "⌃⌥E") { [weak self] in self?.onSnippet?() } }
        if paragraph == nil { paragraph = register(kVK_ANSI_P, id: 4, "⌃⌥P") { [weak self] in self?.onParagraph?() } }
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
        isRecording = on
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
