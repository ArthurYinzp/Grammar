import AppKit
import GrammarCore
import Testing
@testable import Grammar

/// A text view with the habits of the apps Grammar writes into.
final class AppTextView: NSTextView {
    enum Habit {
        case plain
        /// Says yes to the Accessibility write and does nothing (Slack).
        case ignoresWrites
        /// Shows a change to Accessibility only this much later (a busy Chromium editor).
        case showsLate(TimeInterval)
        /// The user types while the fix goes in.
        case userTypes
    }
    var habit = Habit.plain
    /// What the paste reads: never the user's clipboard.
    var clipboard = NSPasteboard.general
    private(set) var pastes = 0
    private var shown: (text: String, until: Date)?

    override func setAccessibilitySelectedText(_ text: String?) {
        switch habit {
        case .plain: super.setAccessibilitySelectedText(text)
        case .ignoresWrites: break
        case .showsLate(let delay):
            shown = (string, Date().addingTimeInterval(delay))
            super.setAccessibilitySelectedText(text)
        case .userTypes: insertText("Oh. ", replacementRange: NSRange(location: 0, length: 0))
        }
    }

    override func accessibilityValue() -> String? {
        if let shown, shown.until > Date() { return shown.text }
        return super.accessibilityValue()
    }

    override func accessibilitySelectedText() -> String? {
        if let shown, shown.until > Date() { return (shown.text as NSString).substring(with: selectedRange()) }
        return super.accessibilitySelectedText()
    }

    override func paste(_ sender: Any?) {
        pastes += 1
        insertText(clipboard.string(forType: .string) ?? "", replacementRange: selectedRange())
    }
}

/// The write as it reaches an app: `SingleFieldSurface` and `AX.replace` on real text fields of a window of the test
/// process, which needs no Accessibility permission. Only the key events and the clipboard are the test's own.
@MainActor
@Suite(.serialized)
final class FieldWriteTests {
    let start = "😀 I has a apple.\nHe go home 👩‍👩‍👧, and he go fast."
    let corrected = "😀 I have an apple.\nHe goes home 👩‍👩‍👧, and he goes fast."
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    let view = AppTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 200))
    let clipboard = NSPasteboard.withUniqueName()
    /// Another app holds ⌘V: the key never arrives.
    var keysArrive = true

    private static let mine = NSUserInterfaceItemIdentifier("FieldWriteTests")
    /// Without this the test process has no windows for Accessibility.
    private static let launched: Void = {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
    }()

    init() {
        Self.launched
        // The test before this one's; other suites have windows of their own.
        NSApp.windows.filter { $0.identifier == Self.mine }.forEach { $0.orderOut(nil) }
        view.isRichText = false
        view.allowsUndo = true
        view.string = start
        view.clipboard = clipboard
        window.identifier = Self.mine
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        window.makeFirstResponder(view)
        clipboard.clearContents()
        clipboard.setString("the user's own copy", forType: .string)
        Clipboard.shared.pb = clipboard
        AX.keys = KeyTarget(frontmost: { getpid() }, focused: { [weak self] _ in try? self?.element() }, post: { [weak self] key, _ in
            guard let self, self.keysArrive else { return }
            if key == 9 { self.view.paste(nil) } else { self.view.deleteBackward(nil) }
        })
        // What Grammar learned about the field of the test before.
        if let el = try? element() { PasteOnly.forget(PasteOnly.kind(of: el, pid: getpid())) }
    }

    deinit {
        AX.keys = KeyTarget()
        Clipboard.shared.pb = .general
    }

    /// The Accessibility element of the window's field, as another app would find it.
    private func element(role: String = "AXTextArea") throws -> AXUIElement {
        let windows = try #require(AX.copy(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement])
        let children = windows.flatMap { AX.copy($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        return try #require(children.first { AX.string($0, kAXRoleAttribute) == role })
    }

    private func write(_ word: String, _ replacement: String, in el: AXUIElement? = nil, read: String? = nil) throws -> WriteOutcome {
        let surface = SingleFieldSurface(try el ?? element())
        let text = try #require(read ?? surface.text())
        return SurfaceWriteCoordinator.replace(in: surface, pid: getpid(), range: (text as NSString).range(of: word),
                                               original: word, replacement: replacement, expected: text)
    }

    /// Opens a review of every mistake in the field.
    private func review() throws -> ReviewController {
        let defaults = UserDefaults(suiteName: "GrammarFieldWriteTests")!
        defaults.removePersistentDomain(forName: "GrammarFieldWriteTests")
        let settings = AppSettings(defaults: defaults), messages = MessagePresenter(settings: settings)
        let checks = ChecksController(settings: settings, models: ModelController(settings: settings), messages: messages, targetBundle: { nil })
        let review = ReviewController(settings: settings, messages: messages, checks: checks, updateBadge: { nil })
        review.secureInputIsOn = { false }
        let surface = SingleFieldSurface(try element()), text = try #require(surface.text()), ns = text as NSString
        let late = ns.range(of: "he go").location + 3
        let edits = [Edit(range: ns.range(of: "has"), original: "has", replacement: "have"),
                     Edit(range: ns.range(of: "a apple"), original: "a apple", replacement: "an apple"),
                     Edit(range: ns.range(of: "go"), original: "go", replacement: "goes"),
                     Edit(range: NSRange(location: late, length: 2), original: "go", replacement: "goes")]
        let snap = FieldSnapshot(surface: surface, pid: getpid(), text: text, selection: nil, frame: surface.frame())
        review.open(ReviewSession(snapshot: snap, scopeLocation: 0, island: false, fieldText: text, basis: text,
                                  list: FixList(text: text, edits: edits), modelName: "Test", cloudProvider: nil,
                                  liveEligible: false,
                                  pipeline: CheckPipeline(client: UnusedCorrector()), auto: false), live: false)
        return review
    }

    private func undoAll() { while view.undoManager?.canUndo == true { view.undoManager?.undo() } }

    /// The clipboard goes back a moment after the write, so the app has read it.
    private func clipboardIsBack() async throws -> Bool {
        for _ in 0..<40 {
            if clipboard.string(forType: .string) == "the user's own copy" { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func oneFixGoesInAfterEmoji() async throws {
        #expect(try write("has", "have") == .written)
        #expect(view.string == start.replacingOccurrences(of: "has", with: "have"))
        #expect(view.pastes == 0, "the clipboard isn't used where the app takes the write")
        try await Task.sleep(for: .milliseconds(20))
        undoAll()
        #expect(view.string == start)
    }

    @Test func applyAllGoesInAndUndoes() async throws {
        let review = try review()
        review.applyAll()
        #expect(view.string == corrected)
        #expect(review.session == nil)
        try await Task.sleep(for: .milliseconds(20))
        undoAll()
        #expect(view.string == start)
    }

    @Test func singleLineField() throws {
        let field = NSTextField(string: "😀 I has a apple.")
        field.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        let content = NSView(frame: view.frame)
        content.addSubview(field)
        window.contentView = content
        window.makeFirstResponder(field)
        #expect(try write("a apple", "an apple", in: element(role: "AXTextField")) == .written)
        #expect(field.stringValue == "😀 I has an apple.")
    }

    @Test func pasteWhereTheWriteIsIgnored() async throws {
        view.habit = .ignoresWrites
        #expect(try write("has", "have") == .written)
        #expect(view.string == start.replacingOccurrences(of: "has", with: "have"))
        #expect(view.pastes == 1)
        #expect(try await clipboardIsBack())
        undoAll()
        #expect(view.string == start)
    }

    @Test func applyAllByPasteKeepsTheClipboard() async throws {
        view.habit = .ignoresWrites
        let review = try review()
        review.applyAll()
        #expect(view.string == corrected)
        #expect(view.pastes > 0)
        #expect(try await clipboardIsBack())
    }

    @Test func aRemovalByKeyDeletesOnlyTheRange() throws {
        view.habit = .ignoresWrites
        #expect(try write(" fast", "") == .written)
        #expect(view.string == start.replacingOccurrences(of: " fast", with: ""))
    }

    /// The app took the write but shows it late: pasting on top of it would write the fix twice.
    @Test func aWriteThatShowsLateIsNotWrittenTwice() throws {
        view.habit = .showsLate(0.5)
        #expect(try write("has", "have") == .written)
        #expect(view.string == start.replacingOccurrences(of: "has", with: "have"))
        #expect(view.pastes == 0)
    }

    @Test func textChangedSinceTheCheckIsLeftAlone() throws {
        let read = start
        view.string = "Well. " + start
        #expect(try write("has", "have", read: read) == .textChanged)
        #expect(view.string == "Well. " + start)
        #expect(view.pastes == 0)
    }

    @Test func textChangingDuringTheWriteIsNotPastedOver() throws {
        view.habit = .userTypes
        #expect(try write("has", "have") == .failed)
        #expect(view.string == "Oh. " + start)
        #expect(view.pastes == 0)
    }

    @Test func nothingIsPastedOnceAnotherAppIsInFront() throws {
        view.habit = .ignoresWrites
        AX.keys.frontmost = { 1 }
        #expect(try write("has", "have") == .untouchedFocusLost)
        #expect(view.string == start)
        #expect(view.pastes == 0)
    }

    @Test func aBlockedPasteChangesNothingAndGivesTheClipboardBack() async throws {
        view.habit = .ignoresWrites
        keysArrive = false
        #expect(try write("has", "have") == .pasteBlocked)
        #expect(view.string == start)
        #expect(try await clipboardIsBack())
    }

    @Test func aPasswordFieldIsNeverRead() throws {
        let field = NSSecureTextField(string: "I has a secret")
        field.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        let content = NSView(frame: view.frame)
        content.addSubview(field)
        window.contentView = content
        let el = try element(role: "AXTextField")
        #expect(throws: AXError2.secureField) { try FieldReader.open(el, pid: getpid()) }
    }
}
