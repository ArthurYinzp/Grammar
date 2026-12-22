import AppKit
import Carbon
import GrammarChecks
import GrammarCore
import Testing
@testable import Grammar

@MainActor
@Suite(.serialized)
struct ParagraphActionsTests {
    final class Client: JSONCompleting, @unchecked Sendable {
        var sent = 0
        func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> LLMClient.Reply {
            sent += 1
            return LLMClient.Reply(text: #"{"versions": ["They went home early.", "They left early for home."]}"#, truncated: false)
        }
    }

    let surface = FakeSurface("😀 Intro.\nThey has went to home very early.\nEnd.")
    let client = Client()
    let actions: ParagraphActionsController
    let paragraph = "They has went to home very early."

    init() {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "GrammarTests.paragraph")!
        defaults.removePersistentDomain(forName: "GrammarTests.paragraph")
        let settings = AppSettings(defaults: defaults)
        let client = client
        actions = ParagraphActionsController(settings: settings, messages: MessagePresenter(settings: settings), client: { client })
        actions.mayWrite = { _ in true }
    }

    private func open() {
        let range = (surface.value as NSString).range(of: paragraph)
        actions.open(ParagraphTarget(surface: surface, pid: getpid(), text: surface.value, range: range,
                                     rect: surface.bounds(range, text: surface.value)))
    }

    private func rewrite() async {
        actions.run(RewriteAction(.improve))
        await actions.task?.value
    }

    @Test func openingSendsNothing() {
        open()
        #expect(actions.isOpen)
        #expect(client.sent == 0)
        #expect(actions.key(kVK_Escape))
        #expect(!actions.isOpen)
    }

    @Test func replacesOnlyTheParagraph() async {
        open()
        await rewrite()
        #expect(client.sent == 1)
        #expect(surface.value.contains(paragraph), "a result alone writes nothing")
        _ = actions.key(kVK_RightArrow)
        _ = actions.key(kVK_Return)
        #expect(surface.value == "😀 Intro.\nThey left early for home.\nEnd.")
        #expect(!actions.isOpen)
    }

    @Test func changedTextIsNotOverwritten() async {
        open()
        await rewrite()
        surface.value = "New. " + surface.value
        let now = surface.value
        actions.replace()
        #expect(surface.value == now)
        #expect(actions.isOpen && actions.note != nil, "the version stays up to copy")
        actions.close()
    }

    @Test func refusedWriteKeepsTheVersion() async {
        surface.readOnly = true
        open()
        await rewrite()
        actions.replace()
        #expect(surface.value.contains(paragraph))
        #expect(actions.isOpen && actions.note != nil)
        actions.close()
    }

    @Test func closingDropsTheAnswer() async {
        open()
        actions.run(RewriteAction(.improve))
        let task = actions.task
        actions.close()
        await task?.value
        #expect(!actions.isOpen)
        #expect(actions.face == .running, "a late answer changes nothing")
    }

    @Test func barSitsLeftOfTheText() {
        let r = CGRect(x: 100, y: 50, width: 300, height: 40)
        let f = ParagraphBarPanel.frame(beside: r, screen: CGRect(x: 0, y: 0, width: 800, height: 600))
        #expect(f.maxX <= r.minX && f.height == 40)
        #expect(ParagraphBarPanel.frame(beside: r.offsetBy(dx: -98, dy: 0), screen: CGRect(x: 0, y: 0, width: 800, height: 600)).minX == 0)
    }

    @Test func gutterFallsBackToCaretLineAcrossPages() {
        final class CrossPageSurface: TextSurface {
            var value = "This is a long paragraph that crosses from one page onto the next page in a document."
            var visible: NSRange?
            var failFullBounds = true
            let anchor = AXUIElementCreateApplication(getpid())
            var valueElements: [AXUIElement] { [] }
            var lifeElements: [AXUIElement] { [] }
            var placesCaretAfterReview: Bool { false }
            func text() -> String? { value }
            func selection() -> NSRange? { NSRange(location: 50, length: 0) }
            func select(_ range: NSRange, in text: String) -> Bool { true }
            func bounds(_ range: NSRange, text: String) -> CGRect? {
                if failFullBounds, range.length > 4 { return nil }
                return CGRect(x: 120, y: 20, width: 12, height: 18)
            }
            func lineRects(_ range: NSRange, in text: String) -> [CGRect]? { nil }
            func hasTextBounds(text: String, visible: NSRange?) -> Bool { true }
            func visibleCharacterRange() -> NSRange? { visible }
            func visibleFrame() -> CGRect? { CGRect(x: 0, y: 0, width: 1000, height: 200) }
            func frame() -> CGRect? { visibleFrame() }
            func isOneTextRun(_ range: NSRange, text: String) -> Bool { true }
            func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                         pasteOnly: Bool, beforeKeystroke: () -> Void, heartbeat: () -> Void) -> WriteOutcome { .failed }
            var textFollowsScroll: Bool { true }
            func carry(_ list: inout FixList, to now: String) -> [Int: Int]? { nil }
            func learnTextFollowsScroll() {}
            func owns(_ el: AXUIElement) -> Bool { CFEqual(el, anchor) }
            func isFocused(pid: pid_t) -> Bool { true }
            var isSecure: Bool { false }
            var settlesLate: Bool { false }
        }

        let cross = CrossPageSurface()
        let full = NSRange(location: 0, length: (cross.value as NSString).length)
        // Full-paragraph bounds fail across a page break: caret-line fallback keeps the bar alive.
        let rect = ParagraphGutterController.rect(of: full, in: cross.value, on: cross, caret: 50)
        #expect(rect == CGRect(x: 120, y: 20, width: 12, height: 18))
        // Stale visibleCharacterRange missing the paragraph right after a page jump still falls back to caret line.
        cross.visible = NSRange(location: 80, length: 5)
        let staleRect = ParagraphGutterController.rect(of: full, in: cross.value, on: cross, caret: 50)
        #expect(staleRect == CGRect(x: 120, y: 20, width: 12, height: 18))
    }
}
