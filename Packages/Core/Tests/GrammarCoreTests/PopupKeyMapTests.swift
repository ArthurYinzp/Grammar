import XCTest
@testable import GrammarCore

final class PopupKeyMapTests: XCTestCase {
    private typealias Code = PopupKeyMap.Code
    private let shift = Shortcut.Mod.shift, cmd = Shortcut.Mod.command
    private let ctrl = Shortcut.Mod.control, opt = Shortcut.Mod.option
    private let hotkey = Shortcut(keyCode: 5, modifiers: Shortcut.Mod.control | Shortcut.Mod.option, key: "G")

    func testDefaultsMatchTheOldFixedKeys() {
        let m = PopupKeyMap.default
        XCTAssertEqual(m.action(keyCode: Code.return, modifiers: 0), .applyAll)
        XCTAssertEqual(m.action(keyCode: Code.keypadEnter, modifiers: 0), .applyAll)
        XCTAssertEqual(m.action(keyCode: Code.return, modifiers: shift), .applyOne)
        XCTAssertEqual(m.action(keyCode: Code.tab, modifiers: 0), .ignore)
        XCTAssertEqual(m.action(keyCode: Code.escape, modifiers: 0), .close)
        XCTAssertEqual(m.action(keyCode: Code.left, modifiers: 0), .previous)
        XCTAssertEqual(m.action(keyCode: Code.up, modifiers: 0), .previous)
        XCTAssertEqual(m.action(keyCode: Code.right, modifiers: 0), .next)
        XCTAssertEqual(m.action(keyCode: Code.down, modifiers: 0), .next)
        // ⌘ without a binding of its own: the key without ⌘ (⌘⏎ must not reach a chat app).
        XCTAssertEqual(m.action(keyCode: Code.return, modifiers: cmd), .applyAll)
        // ⌃ and ⌥ pass on.
        XCTAssertNil(m.action(keyCode: Code.return, modifiers: opt))
        XCTAssertNil(m.action(keyCode: Code.left, modifiers: ctrl))
        XCTAssertNil(m.action(keyCode: 0, modifiers: 0))
        XCTAssertTrue(m.isDefault)
    }

    func testRebinding() {
        var m = PopupKeyMap.default
        m[.ignore] = Shortcut(keyCode: 2, modifiers: cmd, key: "D")
        m[.previous] = Shortcut(keyCode: Code.up, modifiers: 0, key: "↑")
        XCTAssertEqual(m.action(keyCode: 2, modifiers: cmd), .ignore)
        XCTAssertNil(m.action(keyCode: 2, modifiers: 0))
        XCTAssertNil(m.action(keyCode: Code.tab, modifiers: 0))
        XCTAssertEqual(m.action(keyCode: Code.up, modifiers: 0), .previous)
        // ← no longer bound; ↓ still follows →.
        XCTAssertNil(m.action(keyCode: Code.left, modifiers: 0))
        XCTAssertEqual(m.action(keyCode: Code.down, modifiers: 0), .next)
        XCTAssertTrue(m.isPopupKey(2))
        XCTAssertFalse(m.isPopupKey(Code.tab))
        XCTAssertFalse(m.isDefault)
    }

    func testAliasYieldsToAnExplicitBinding() {
        var m = PopupKeyMap.default
        m[.ignore] = Shortcut(keyCode: Code.down, modifiers: 0, key: "↓")
        XCTAssertEqual(m.action(keyCode: Code.down, modifiers: 0), .ignore)
        XCTAssertEqual(m.action(keyCode: Code.up, modifiers: 0), .previous)
    }

    func testProblems() {
        let m = PopupKeyMap.default
        let letter = Shortcut(keyCode: 38, modifiers: 0, key: "J")
        XCTAssertEqual(m.problem(binding: letter, to: .next, hotkey: hotkey), .needsModifier)
        XCTAssertEqual(m.problem(binding: Shortcut(keyCode: 38, modifiers: shift, key: "J"), to: .next, hotkey: hotkey),
                       .needsModifier)
        XCTAssertNil(m.problem(binding: Shortcut(keyCode: 38, modifiers: cmd, key: "J"), to: .next, hotkey: hotkey))
        XCTAssertNil(m.problem(binding: Shortcut(keyCode: 122, modifiers: 0, key: "F1"), to: .next, hotkey: hotkey))
        XCTAssertEqual(m.problem(binding: Shortcut(keyCode: Code.tab, modifiers: 0, key: "⇥"), to: .next, hotkey: hotkey),
                       .usedBy(.ignore))
        // Keypad Enter is Return.
        XCTAssertEqual(m.problem(binding: Shortcut(keyCode: Code.keypadEnter, modifiers: 0, key: "⌤"), to: .ignore, hotkey: hotkey),
                       .usedBy(.applyAll))
        // Its own key again is fine.
        XCTAssertNil(m.problem(binding: m[.ignore], to: .ignore, hotkey: hotkey))
        XCTAssertEqual(m.problem(binding: hotkey, to: .close, hotkey: hotkey), .usedByHotkey)
        XCTAssertNil(m.action(using: hotkey))
        XCTAssertEqual(m.action(using: Shortcut(keyCode: Code.return, modifiers: shift, key: "⏎")), .applyOne)
    }

    func testGuardRolesKeepTheOldRules() {
        let m = PopupKeyMap.default
        XCTAssertEqual(m.guardRole(keyCode: Code.return, modifiers: 0), .apply)
        XCTAssertEqual(m.guardRole(keyCode: Code.return, modifiers: cmd), .apply)
        XCTAssertEqual(m.guardRole(keyCode: Code.keypadEnter, modifiers: 0), .apply)
        XCTAssertEqual(m.guardRole(keyCode: Code.tab, modifiers: 0), .other)
        XCTAssertEqual(m.guardRole(keyCode: Code.tab, modifiers: shift), .other)
        XCTAssertNil(m.guardRole(keyCode: Code.tab, modifiers: cmd))
        XCTAssertEqual(m.guardRole(keyCode: Code.up, modifiers: 0), .other)
        XCTAssertNil(m.guardRole(keyCode: Code.right, modifiers: ctrl))
        XCTAssertEqual(m.guardRole(keyCode: Code.escape, modifiers: 0), .close(drop: true))
        XCTAssertEqual(m.guardRole(keyCode: Code.escape, modifiers: opt | cmd), .close(drop: false))
        XCTAssertNil(m.guardRole(keyCode: 0, modifiers: 0))
    }

    func testGuardFollowsRebinding() {
        var m = PopupKeyMap.default
        m[.applyAll] = Shortcut(keyCode: 38, modifiers: cmd, key: "J")
        m[.close] = Shortcut(keyCode: 122, modifiers: 0, key: "F1")
        XCTAssertEqual(m.guardRole(keyCode: 38, modifiers: cmd), .apply)
        XCTAssertNil(m.guardRole(keyCode: 38, modifiers: 0))  // a plain J is typing
        XCTAssertEqual(m.guardRole(keyCode: Code.return, modifiers: shift), .apply)  // ⇧⏎ still applies one
        XCTAssertNil(m.guardRole(keyCode: Code.escape, modifiers: 0))
        XCTAssertEqual(m.guardRole(keyCode: 122, modifiers: 0), .close(drop: true))
    }

    func testCodableKeepsBindingsAndFillsMissingOnes() throws {
        var m = PopupKeyMap.default
        m[.next] = Shortcut(keyCode: 47, modifiers: cmd, key: ".")
        let back = try JSONDecoder().decode(PopupKeyMap.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
        let partial = try JSONDecoder().decode(PopupKeyMap.self, from: Data(#"{"bindings":{}}"#.utf8))
        XCTAssertEqual(partial, .default)
    }

    func testFunctionKeys() {
        XCTAssertEqual(Shortcut.functionKeys.count, 20)
        XCTAssertTrue(Shortcut(keyCode: 122, modifiers: 0, key: "F1").isFunctionKey)
        XCTAssertTrue(Shortcut(keyCode: 96, modifiers: 0, key: "F5").isFunctionKey)
        XCTAssertFalse(Shortcut(keyCode: 5, modifiers: Shortcut.Mod.control, key: "G").isFunctionKey)
        // A bare function key is a valid popup key, and can't be both a popup key and the hotkey.
        let f5 = Shortcut(keyCode: 96, modifiers: 0, key: "F5")
        XCTAssertNil(PopupKeyMap.default.problem(binding: f5, to: .close, hotkey: hotkey))
        XCTAssertEqual(PopupKeyMap.default.problem(binding: f5, to: .close, hotkey: f5), .usedByHotkey)
    }
}
