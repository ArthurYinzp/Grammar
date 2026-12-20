import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct ParagraphActionTests {
    @Test func findsTheParagraphOfTheCaret() {
        let text = "Intro.\n  😀 This is the second paragraph of the text.  \n\n• A list item with enough words in it\nif x { y() }"
        let ns = text as NSString
        func at(_ word: String) -> String? {
            ParagraphLocator.paragraph(at: ns.range(of: word).location, in: text).map(ns.substring(with:))
        }
        #expect(at("second") == "😀 This is the second paragraph of the text.")
        #expect(at("list") == "A list item with enough words in it")
        #expect(at("Intro") == nil, "too short")
        // After the trailing spaces, still on the line.
        let end = NSMaxRange(ns.range(of: "text.  "))
        #expect(ParagraphLocator.paragraph(at: end, in: text) != nil)
        #expect(ParagraphLocator.paragraph(at: end + 1, in: text) == nil, "the empty line")
        #expect(ParagraphLocator.paragraph(at: ns.length + 1, in: text) == nil)
        let r = ns.range(of: "second")
        #expect(ParagraphLocator.paragraph(at: r.location, in: text, code: [r]) == nil)
        #expect(ParagraphLocator.paragraph(at: 2, in: "这是一个中文段落，里面没有任何英文内容，所以不应该显示。") == nil)
    }

    @Test func versionsKeepLinksAndStayOneParagraph() {
        let original = "Please see https://example.com/a for the details of the plan."
        #expect(ParagraphVersions.usable(["See the plan.", original, "Details:\nhttps://example.com/a",
                                          "Details: https://example.com/a", "详情 https://example.com/a"], for: original)
            == ["Details: https://example.com/a"])
    }

    @Test func versionsPreserveFactsNamesCitationsAndDictionary() {
        let original = "Dr Alice Smith reported 40 cases in 2024 (Smith, 2024)."
        let good = "In 2024, Dr Alice Smith reported 40 cases (Smith, 2024)."
        let versions = ParagraphVersions.usable([
            good,
            "In 2024, Dr Alice Smith reported 41 cases (Smith, 2024).",
            "In 2024, Dr Alice Smith reported 40 cases.",
            "In 2024, Dr Bob Smith reported 40 cases (Smith, 2024).",
        ], for: original)
        #expect(versions == [good])

        let dictionaryText = "The qwerty build works."
        let context = AdvancedPromptContext(personalDictionary: ["qwerty"])
        #expect(ParagraphVersions.usable(["The different build works."], for: dictionaryText, context: context).isEmpty)
        #expect(ParagraphVersions.usable(["The qwerty build works well."], for: dictionaryText, context: context)
            == ["The qwerty build works well."])
    }

    @Test func rewriteSendsStyleAndSpelling() async throws {
        let client = FakeClient { _, _ in #"{"versions": ["We met on Monday.", "On Monday, we met."]}"# }
        let r = try await RewriteAction(.shorter).run("We have had a meeting on the Monday.", context: CheckContext(variant: .uk), client: client)
        #expect(r.versions == ["We met on Monday.", "On Monday, we met."])
        #expect(client.calls.count == 1)
        #expect(client.calls[0].user.contains(RewriteAction.Style.shorter.goal))
        #expect(client.calls[0].user.contains("British"))
    }

    @Test func badRepliesAreErrors() async {
        let text = "We have had a meeting on the Monday."
        await #expect(throws: ParagraphActionError.unreadable) {
            try await RewriteAction(.improve).run(text, context: CheckContext(), client: FakeClient { _, _ in "sorry" })
        }
        await #expect(throws: ParagraphActionError.noVersion) {
            try await RewriteAction(.improve).run(text, context: CheckContext(), client: FakeClient { _, _ in #"{"versions": []}"# })
        }
        let unused = FakeClient { _, _ in "{}" }
        await #expect(throws: ParagraphActionError.tooShort) {
            try await AIRateAction().run(text, context: CheckContext(), client: unused)
        }
        #expect(unused.calls.isEmpty, "nothing is sent for a paragraph that is too short")
    }

    @Test func aiRateOffersThePlainerParagraph() async throws {
        let flagged = "This pivotal endeavour delves into a rich tapestry of ideas."
        let text = flagged + " We measured forty samples in March and nine of them failed, mostly because the seals were old."
        let client = FakeClient { _, _ in
            #"{"score": 70, "confidence": 0.8, "reason": "Stock words.", "sentences": [{"quote": "\#(flagged)", "patterns": [], "rewrite": "This project looks at several ideas."}]}"#
        }
        let r = try await AIRateAction().run(text, context: CheckContext(), client: client)
        #expect(r.insight?.scores.first?.id == "ai-rate")
        #expect(r.versions == [text.replacingOccurrences(of: flagged, with: "This project looks at several ideas.")])
    }

    @Test func registryHasStreamlinedUniqueActions() {
        let ids = ParagraphActionRegistry.standard.actions.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ParagraphActionRegistry.standard.actions(in: .check).map(\.id) == ["ai-rate", "reader-reactions"])
        #expect(ParagraphActionRegistry.standard.actions(in: .rewrite).map(\.id)
            == ["rewrite-improve", "rewrite-shorter", "rewrite-formal", "rewrite-casual", "rewrite-academic"])
    }
}
