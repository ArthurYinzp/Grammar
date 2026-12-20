import Foundation

/// A keyboard shortcut as recorded in Settings (design_code.md §8.5): a virtual key code (`kVK_*`), Carbon
/// modifier flags and the key's label as recorded ("G", "⏎", "Space", "F5"). Used for the global check
/// shortcut and for the popup keys. The AppKit side (recording from an `NSEvent`, glyphs) is in the app.
public struct Shortcut: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var key: String

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// Carbon modifier flags (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`), so Core needs no Carbon.
    public enum Mod {
        public static let command: UInt32 = 0x0100
        public static let shift: UInt32 = 0x0200
        public static let option: UInt32 = 0x0800
        public static let control: UInt32 = 0x1000
        public static let all: UInt32 = command | shift | option | control
        /// The modifiers that turn a key into a shortcut (⇧ alone only changes the character).
        public static let shortcut: UInt32 = command | option | control
    }

    /// F1–F20 (`kVK_F1`…`kVK_F20`): they type nothing, so they can be a shortcut on their own, the global one
    /// included.
    public static let functionKeys: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    public var isFunctionKey: Bool { Self.functionKeys.contains(keyCode) }

    /// The key code with keypad Enter folded into Return: one binding answers to both keys.
    var canonicalKeyCode: UInt32 { keyCode == PopupKeyMap.Code.keypadEnter ? PopupKeyMap.Code.return : keyCode }

    /// Same key and the same ⌃ ⌥ ⇧ ⌘ (keypad Enter counts as Return).
    public func sameChord(as other: Shortcut) -> Bool {
        canonicalKeyCode == other.canonicalKeyCode && modifiers & Mod.all == other.modifiers & Mod.all
    }
}

/// The keys of a correction popup (card, bubble, island; design_code.md §5.4, §8.5).
public enum PopupAction: String, CaseIterable, Codable, Sendable {
    case applyAll, applyOne, ignore, previous, next, close
}

/// Which key does what in a correction popup, as set in Settings › Shortcuts. Defaults: ⏎ apply all,
/// ⇧⏎ apply this, ⇥ ignore, ← previous, → next, Esc close. Pure, so the matching rules are unit-tested; the
/// popup's key monitor (`PopupKeys`) and the key guard (`KeyGuard`) ask it.
///
/// Matching keeps what the fixed keys did before they could be changed: keypad Enter works like Return, ↑ and ↓
/// work like ← and → while ← and → are bound and ↑ and ↓ are free, and a key with ⌘ held that has no binding of
/// its own does what the key without ⌘ does (so ⌘⏎ applies rather than reaching a chat app, where it sends).
public struct PopupKeyMap: Codable, Equatable, Sendable {
    /// Key codes the rules need (`kVK_*` values).
    public enum Code {
        public static let `return`: UInt32 = 36
        public static let keypadEnter: UInt32 = 76
        public static let tab: UInt32 = 48
        public static let escape: UInt32 = 53
        public static let left: UInt32 = 123
        public static let right: UInt32 = 124
        public static let down: UInt32 = 125
        public static let up: UInt32 = 126
    }

    public static let `default` = PopupKeyMap(bindings: [
        .applyAll: Shortcut(keyCode: Code.return, modifiers: 0, key: "⏎"),
        .applyOne: Shortcut(keyCode: Code.return, modifiers: Shortcut.Mod.shift, key: "⏎"),
        .ignore: Shortcut(keyCode: Code.tab, modifiers: 0, key: "⇥"),
        .previous: Shortcut(keyCode: Code.left, modifiers: 0, key: "←"),
        .next: Shortcut(keyCode: Code.right, modifiers: 0, key: "→"),
        .close: Shortcut(keyCode: Code.escape, modifiers: 0, key: "Esc"),
    ])

    /// Stored bindings; an action missing here (a map saved by an older build) uses its default.
    private var bindings: [PopupAction: Shortcut]

    public init(bindings: [PopupAction: Shortcut] = [:]) {
        self.bindings = bindings
    }

    public subscript(action: PopupAction) -> Shortcut {
        get { bindings[action] ?? Self.default.bindings[action]! }
        set { bindings[action] = newValue }
    }

    public var isDefault: Bool { PopupAction.allCases.allSatisfy { self[$0] == Self.default[$0] } }

    public static func == (a: PopupKeyMap, b: PopupKeyMap) -> Bool {
        PopupAction.allCases.allSatisfy { a[$0] == b[$0] }
    }

    // Stored as {"bindings": {"applyAll": {…}, …}}; unknown actions are dropped, missing ones use the default.
    private enum CodingKeys: String, CodingKey { case bindings }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: CodingKeys.self).decode([String: Shortcut].self, forKey: .bindings)
        var bindings: [PopupAction: Shortcut] = [:]
        for (k, v) in raw { if let a = PopupAction(rawValue: k) { bindings[a] = v } }
        self.bindings = bindings
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) }), forKey: .bindings)
    }

    // MARK: Matching (the popup's key monitor)

    /// The action a key-down with these Carbon modifiers triggers, or nil (the key passes on).
    public func action(keyCode: UInt32, modifiers: UInt32) -> PopupAction? {
        let mods = modifiers & Shortcut.Mod.all
        if let a = exact(keyCode: keyCode, modifiers: mods) { return a }
        // ⌘ with no binding of its own: the key without ⌘.
        if mods & Shortcut.Mod.command != 0, let a = exact(keyCode: keyCode, modifiers: mods & ~Shortcut.Mod.command) {
            return a
        }
        return nil
    }

    /// Whether `keyCode` belongs to the popup (its key-up is not handed on).
    public func isPopupKey(_ keyCode: UInt32) -> Bool {
        let probe = Shortcut(keyCode: keyCode, modifiers: 0, key: "")
        return PopupAction.allCases.contains { self[$0].canonicalKeyCode == probe.canonicalKeyCode }
            || alias(of: keyCode) != nil
    }

    private func exact(keyCode: UInt32, modifiers: UInt32) -> PopupAction? {
        let probe = Shortcut(keyCode: keyCode, modifiers: modifiers, key: "")
        if let a = PopupAction.allCases.first(where: { self[$0].sameChord(as: probe) }) { return a }
        if let a = alias(of: keyCode), self[a].modifiers & Shortcut.Mod.all == modifiers { return a }
        return nil
    }

    /// ↑ for previous and ↓ for next, while those are bound to ← and → and ↑ ↓ do nothing else.
    private func alias(of keyCode: UInt32) -> PopupAction? {
        let (action, arrow): (PopupAction, UInt32)
        switch keyCode {
        case Code.up: (action, arrow) = (.previous, Code.left)
        case Code.down: (action, arrow) = (.next, Code.right)
        default: return nil
        }
        guard self[action].keyCode == arrow,
              !PopupAction.allCases.contains(where: { self[$0].keyCode == keyCode }) else { return nil }
        return action
    }

    // MARK: Recording (Settings › Shortcuts)

    /// Why a recorded key can't become a popup key.
    public enum Problem: Equatable, Sendable {
        /// A key that types a character, with none of ⌃ ⌥ ⌘: it would stop that character from being typed
        /// while a popup is up.
        case needsModifier
        /// Another popup action already has this key.
        case usedBy(PopupAction)
        /// The global check shortcut is this key.
        case usedByHotkey
    }

    /// Keys that type nothing, so they can be popup keys on their own: Return, keypad Enter, Tab, Esc, Delete,
    /// Forward Delete, the arrows, Home, End, Page Up, Page Down and F1–F20.
    public static let plainKeys: Set<UInt32> = Set([
        36, 76, 48, 53, 51, 117, 123, 124, 125, 126, 115, 119, 116, 121,
    ]).union(Shortcut.functionKeys)

    /// Why `shortcut` can't be the key of `action`, or nil when it can.
    public func problem(binding shortcut: Shortcut, to action: PopupAction, hotkey: Shortcut) -> Problem? {
        if shortcut.modifiers & Shortcut.Mod.shortcut == 0, !Self.plainKeys.contains(shortcut.keyCode) {
            return .needsModifier
        }
        if shortcut.sameChord(as: hotkey) { return .usedByHotkey }
        if let other = PopupAction.allCases.first(where: { $0 != action && self[$0].sameChord(as: shortcut) }) {
            return .usedBy(other)
        }
        return nil
    }

    /// The popup action that already uses `hotkey`, if any (the global shortcut is checked against these).
    public func action(using hotkey: Shortcut) -> PopupAction? {
        PopupAction.allCases.first { self[$0].sameChord(as: hotkey) }
    }

    // MARK: Key guard (keys held while fixes are written)

    /// What the key guard does with a key-down while it holds keys.
    public enum GuardRole: Equatable, Sendable {
        /// An apply key: dropped while the guard holds keys, including the short tail after Apply all.
        case apply
        /// The close key: asks a running apply to stop; `drop` when no extra ⌃ ⌥ ⌘ is held (with one it is a
        /// shortcut, such as ⌥⌘Esc, and still reaches the system).
        case close(drop: Bool)
        /// Ignore, previous or next: dropped during an apply.
        case other
    }

    /// The guard's role for a key-down, or nil when the key is not a popup key (it passes). An apply key is held
    /// with any extra modifier (⌘⏎ sends in chat apps); the other keys only with the same ⌃ ⌥ ⌘ as their binding,
    /// so ⌘⇥ and ⌃→ keep working.
    public func guardRole(keyCode: UInt32, modifiers: UInt32) -> GuardRole? {
        let probe = Shortcut(keyCode: keyCode, modifiers: modifiers, key: "")
        let mods = modifiers & Shortcut.Mod.shortcut
        for a in [PopupAction.applyAll, .applyOne] {
            let b = self[a]
            if b.canonicalKeyCode == probe.canonicalKeyCode, b.modifiers & modifiers & Shortcut.Mod.all == b.modifiers & Shortcut.Mod.all {
                return .apply
            }
        }
        let close = self[.close]
        if close.canonicalKeyCode == probe.canonicalKeyCode {
            return .close(drop: close.modifiers & Shortcut.Mod.shortcut == mods)
        }
        for a in [PopupAction.ignore, .previous, .next] {
            let b = self[a]
            if b.canonicalKeyCode == probe.canonicalKeyCode, b.modifiers & Shortcut.Mod.shortcut == mods { return .other }
        }
        if let a = alias(of: keyCode), self[a].modifiers & Shortcut.Mod.shortcut == mods { return .other }
        return nil
    }
}
