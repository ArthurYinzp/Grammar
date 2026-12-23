import AppKit
import GrammarChecks
import GrammarCore
import Testing
@testable import Grammar

/// The document panel sends text only when a button is pressed, and only when the answer can be used.
@MainActor
@Suite(.serialized)
struct InsightsControllerTests {
    final class Client: RemoteChatClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent = 0
        var sent: Int { lock.withLock { _sent } }
        var reply = #"{"score": 20, "sentences": []}"#
        func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
            lock.withLock { _sent += 1 }
            return ModelReply(text: reply, truncated: false)
        }
        func correct(_ text: String, system: String) async throws -> ModelReply {
            lock.withLock { _sent += 1 }
            return ModelReply(text: text, truncated: false)
        }
    }

    let client = Client()
    let insights: InsightsController
    static let long = Array(repeating: "The team met on Monday to talk about the garden.", count: 10).joined(separator: " ")
    static let short = "The team met on Monday to talk about the garden."

    init() {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "GrammarTests.insights")!
        defaults.removePersistentDomain(forName: "GrammarTests.insights")
        let settings = AppSettings(defaults: defaults)
        let client = client
        insights = InsightsController(settings: settings, models: ModelController(settings: settings),
                                      messages: MessagePresenter(settings: settings), client: { client })
        insights.syncLLMInfo()
    }

    private let field = FakeSurface("")

    private func open(_ text: String, tab: DocumentModel.Tab) {
        insights.secureInputIsOn = { false }
        field.value = text
        #expect(insights.take(FieldSnapshot(surface: field, pid: getpid(), text: text, selection: nil, frame: nil), opening: true))
        insights.model.tab = tab
    }

    @Test func aButtonUsesTheTextTheFieldHoldsNow() async {
        open(Self.long, tab: .originality)
        insights.run(.aiRate)
        await insights.tasks[.aiRate]?.value
        #expect(insights.model.insights[.aiRate] != nil)

        field.value = "New start. " + Self.long
        insights.run(.tone)
        #expect(insights.model.text == field.value)
        #expect(insights.model.insights[.aiRate] == nil, "found in the old text")
        await insights.tasks[.tone]?.value
        #expect(client.sent == 2)
    }

    @Test func aSelectionIsFollowedWhenTheTextAroundItChanges() {
        insights.secureInputIsOn = { false }
        field.value = "Intro. " + Self.short + " End."
        let r = (field.value as NSString).range(of: Self.short)
        _ = insights.take(FieldSnapshot(surface: field, pid: getpid(), text: field.value, selection: r, frame: nil), opening: true)
        field.value = "A longer intro. " + Self.short + " End."
        insights.run(.tone)
        #expect(insights.model.text == Self.short && insights.model.isSelection)
        #expect(insights.model.offset == 16)
        insights.hide()
    }

    @Test func nothingIsSentWhenTheFieldCantBeRead() {
        open(Self.long, tab: .tone)
        insights.secureInputIsOn = { true }
        insights.run(.tone)
        #expect(client.sent == 0 && insights.tasks[.tone] == nil)
        #expect(insights.model.errors[.tone] == "The field can't be read any more")
    }

    @Test func refreshKeepsTheTabAndWhatWasPasted() {
        open("Dear Sam,\n\nThank you for your email about the garden.\n\nKind regards,\nAlex", tab: .rewrite)
        insights.model.emailContextText = "Can you come on Monday?"
        field.value += "\nPS: see you soon."
        #expect(insights.take(FieldSnapshot(surface: field, pid: getpid(), text: field.value, selection: nil, frame: nil), opening: false))
        #expect(insights.model.tab == .rewrite)
        #expect(insights.model.emailContextText == "Can you come on Monday?")
        #expect(insights.model.text == field.value)
    }

    @Test func aiMarksFollowTheField() {
        field.value = Self.long
        let marks = OriginalityHighlights()
        var inFront = true
        marks.isInFront = { _ in inFront }
        let snap = FieldSnapshot(surface: field, pid: getpid(), text: field.value, selection: nil, frame: nil)
        marks.show(.init(snapshot: snap, offset: 0, entries: [.init(range: NSRange(location: 0, length: 20), level: .high)]))
        #expect(marks.shown?.count == 1)
        inFront = false
        marks.appActivated()
        #expect(marks.shown == nil, "another app is in front")
        inFront = true
        marks.appActivated()
        #expect(marks.shown?.count == 1)
        marks.spaceChanged()
        #expect(marks.shown == nil)
        field.value += " More."
        marks.appActivated()
        #expect(marks.shown == nil, "the text changed")
        marks.hide()
    }

    @Test func openingAnyTabSendsNothing() async {
        open(Self.long, tab: .originality)
        insights.show()
        for tab in DocumentModel.Tab.allCases {
            insights.model.tab = tab
            insights.model.actions.syncAIHighlights()
            for task in insights.tasks.values { await task.value }
        }
        #expect(insights.isVisible)
        #expect(client.sent == 0)
        insights.hide()
    }

    @Test func theAIRateIsSentOnlyWhenTheTextIsLongEnough() async {
        open(Self.short, tab: .originality)
        insights.run(.aiRate)
        await insights.tasks[.aiRate]?.value
        #expect(client.sent == 0)
        #expect(insights.model.errors[.aiRate] == AIRateScale.tooShort && !insights.model.busy.contains(.aiRate))

        open(Self.long, tab: .originality)
        insights.run(.aiRate)
        await insights.tasks[.aiRate]?.value
        #expect(client.sent == 1)
        #expect(insights.model.insights[.aiRate] != nil && insights.model.errors.isEmpty)
    }

    @Test func similarityOfAShortTextLeavesTheJudgeOut() {
        func ids(_ text: String) -> [CheckID] {
            InsightsController.originalityChecks(for: text, client: client, sources: [], provider: "deepseek").map(\.descriptor.id)
        }
        #expect(ids(Self.short) == [.similarity])
        #expect(ids(Self.long) == [.aiRate, .similarity])
    }

    @Test func aRunWithoutAResultSaysWhy() async {
        open("Too short.", tab: .tone)
        insights.run(.tone)
        await insights.tasks[.tone]?.value
        #expect(client.sent == 0 && insights.model.errors[.tone] == "Needs more text")

        open(Self.long, tab: .tone)
        client.reply = "{}"
        insights.run(.tone)
        await insights.tasks[.tone]?.value
        #expect(client.sent == 1 && insights.model.errors[.tone] == "The answer couldn't be read")
    }
}
