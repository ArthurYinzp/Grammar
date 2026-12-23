import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct ParagraphActionTests {
    @Test func aMissSaysWhy() {
        func miss(_ text: String, code: [NSRange] = []) -> ParagraphLocator.Miss? {
            if case .failure(let m) = ParagraphLocator.find(at: 1, in: text, code: code) { return m }
            return nil
        }
        #expect(miss("Hi there.") == .tooShort)
        #expect(miss("\n\n") == .noParagraph)
        #expect(miss("这是一个中文段落，里面没有任何英文内容，所以不应该显示。") == .notEnglish)
        let line = "The team met on Monday to talk about the garden."
        #expect(miss(line, code: [NSRange(location: 0, length: 10)]) == .code)
        #expect(miss(line) == nil)
    }

    @Test func theAIRateNeedsFiftyWords() {
        let line = "The team met on Monday to talk about the garden. "
        #expect(AIRateAction().unavailable(for: line) == AIRateScale.tooShort)
        #expect(AIRateAction().unavailable(for: String(repeating: line, count: 6)) == nil)
    }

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

    private static let levels = WordLevels([("help", .a2), ("plan", .a2), ("big", .a2), ("strategy", .b2), ("mitigate", .c2),
                                            ("ameliorate", .c2), ("exacerbate", .c2)])

    @Test func levelsFollowInflectionsAndIgnoreUnknownWords() {
        #expect(Self.levels.level(of: "Plans") == .a2)
        #expect(Self.levels.level(of: "planned") == .a2)
        #expect(Self.levels.level(of: "bigger") == .a2)
        #expect(Self.levels.level(of: "strategies") == .b2)
        #expect(Self.levels.level(of: "mitigating") == .c2)
        #expect(Self.levels.level(of: "metformin") == nil)
    }

    @Test func bundledListsKnowCommonAdvancedAndAcademicWords() {
        for (word, level) in [("help", EnglishLevel.a2), ("colour", .a2), ("color", .a2), ("facilitates", .b2), ("robust", .c1)] {
            #expect(WordLevels.bundled.level(of: word) == level, "\(word)")
        }
        #expect(WordList.academic.count > 900 && WordList.isAcademic("absorbed") && !WordList.isAcademic("train"))
    }

    @Test func onlyWordsTheRewriteAddsCount() {
        #expect(RewriteVocabulary.introduced(in: "Smith mitigates risks. Strategies help NHS staff.",
                                             comparedWith: "Smith's strategy mitigated a risk.") == ["help", "staff"])
    }

    @Test func aRewriteAboveTheLevelIsAskedForOnceMoreWithTheWords() async throws {
        let text = "This plan can make the problem small and help people."
        let hard = #"{"versions": ["This strategy can mitigate and ameliorate the problem and help people."]}"#
        let easy = #"{"versions": ["This plan can make the problem smaller and help people."]}"#
        let client = FakeClient { user, _ in user.contains("mitigate") ? easy : hard }
        let action = RewriteAction(.improve, levels: Self.levels)
        let r = try await action.run(text, context: CheckContext(level: .b1), client: client)
        #expect(r.versions == ["This plan can make the problem smaller and help people."])
        #expect(r.level == .b1 && r.aboveLevel == [[]])
        #expect(client.calls.count == 2)
        #expect(client.calls[0].user.contains("CEFR B1"))
        #expect(client.calls[1].user.contains("above the writer's level"))
        #expect(client.calls[0].system == client.calls[1].system)

        // Still hard: the first answer stays, with its words named, and there is no third request.
        let stubborn = FakeClient { _, _ in hard }
        let kept = try await action.run(text, context: CheckContext(level: .b1), client: stubborn)
        #expect(kept.aboveLevel == [["strategy", "mitigate", "ameliorate"]])
        #expect(stubborn.calls.count == 2)

        // Within the level, or no level: one request.
        for level in [EnglishLevel.c2, nil] {
            let once = FakeClient { _, _ in hard }
            _ = try await action.run(text, context: CheckContext(level: level), client: once)
            #expect(once.calls.count == 1)
        }
    }

    @Test func inventedWordsAreNeverOffered() async throws {
        let action = RewriteAction(.academic, isWord: { $0 != "utilizement" })
        let client = FakeClient { _, _ in #"{"versions": ["The utilizement of tests helps.", "Using tests helps."]}"# }
        let r = try await action.run("The use of tests helps.", context: CheckContext(), client: client)
        #expect(r.versions == ["Using tests helps."])
        #expect(client.calls.count == 2 && client.calls[1].user.contains("utilizement"))
        #expect(r.newTerms == [[]])
        let longer = FakeClient { _, _ in #"{"versions": ["Diagnostic tests facilitate treatment."]}"# }
        #expect(try await RewriteAction(.academic).run("Tests help treatment.", context: CheckContext(), client: longer).newTerms
            == [["diagnostic", "facilitate"]])
        let mine = CheckContext(personalDictionary: PersonalDictionary.parse("utilizement"))
        #expect(try await action.run("The use of tests helps.", context: mine, client: client).versions.count == 2)
    }

    @Test func aParaphraseWithAnInventedWordIsAskedForOnceMoreAndNeverOffered() async throws {
        let text = "The use of tests helps."
        let bad = #"{"versions": ["The utilizement of tests helps.", "Using tests helps."]}"#
        let isWord: @Sendable (String) async -> Bool = { $0 != "utilizement" }

        // Still there after the retry: that version is left out, and there is no third request.
        let stubborn = FakeClient { _, _ in bad }
        let kept = try await ParaphraseCheck(client: stubborn, isWord: isWord).run(CheckInput(text: text))
        #expect(kept.insights.first?.items == ["Using tests helps."])
        #expect(kept.findings.map(\.edit.replacement) == ["Using tests helps."])
        #expect(kept.sent == 2 && stubborn.calls.count == 2)
        #expect(stubborn.calls[1].user.contains("Do not use them: utilizement"))
        #expect(stubborn.calls[0].system == stubborn.calls[1].system)

        // The second answer is better: it is the one offered.
        let better = FakeClient { user, _ in
            user.contains("utilizement") ? #"{"versions": ["Tests are helpful.", "Using tests helps."]}"# : bad
        }
        #expect(try await ParaphraseCheck(client: better, isWord: isWord).run(CheckInput(text: text)).insights.first?.items
            == ["Tests are helpful.", "Using tests helps."])

        // An unreadable second answer leaves the first; no usable version at all is an error, not an empty page.
        let once = FakeClient { user, _ in user.contains("utilizement") ? "sorry" : bad }
        #expect(try await ParaphraseCheck(client: once, isWord: isWord).run(CheckInput(text: text)).insights.first?.items
            == ["Using tests helps."])
        let none = FakeClient { _, _ in #"{"versions": ["The utilizement of tests helps."]}"# }
        await #expect(throws: RewriteError.noVersion) {
            _ = try await ParaphraseCheck(client: none, isWord: isWord).run(CheckInput(text: text))
        }

        // Known words: one request.
        let fine = FakeClient { _, _ in #"{"versions": ["Using tests helps."]}"# }
        _ = try await ParaphraseCheck(client: fine, isWord: isWord).run(CheckInput(text: text))
        #expect(fine.calls.count == 1)
    }

    @Test func aParaphraseAboveTheLevelIsAskedForOnceMore() async throws {
        let text = "This plan can make the problem small and help people."
        let client = FakeClient { user, _ in
            user.contains("above the writer's level") ? #"{"versions": ["This plan can make the problem smaller and help people."]}"#
                : #"{"versions": ["This strategy can mitigate and ameliorate the problem and help people."]}"#
        }
        let out = try await ParaphraseCheck(client: client, levels: Self.levels)
            .run(CheckInput(text: text, context: CheckContext(level: .b1)))
        #expect(out.insights.first?.items == ["This plan can make the problem smaller and help people."])
        #expect(client.calls.count == 2)
    }

    @Test func theLevelReachesEveryPromptAndNothingChangesWithoutIt() {
        let text = "Thanks for the mail. I will answer you soon about the date."
        let client = FakeClient { _, _ in "{}" }
        for level in EnglishLevel.allCases {
            let with = CheckInput(text: text, context: CheckContext(level: level))
            let without = CheckInput(text: text)
            let mark = "CEFR \(level.rawValue) "
            for check in [EmailComposeCheck(client: client), ParaphraseCheck(client: client), AIJudgeCheck(client: client)] as [any DocumentLLMCheck] {
                #expect(check.user(with).contains(mark))
                #expect(!check.user(without).contains("CEFR"))
            }
            #expect(with.context.advancedContext.promptBlock.contains(mark))
            #expect(with.context.advancedContext.promptBlock.contains("never limits the correction of mistakes"))
        }
        #expect(CheckContext().advancedContext.promptBlock
            == "<writing_context>\nLanguage variant: American English\n</writing_context>\n")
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
        let text = flagged + " We measured forty samples in March and nine of them failed, mostly because the seals were old. Sam "
            + "replaced the seals in April, and we ran the whole set again with the same water and the same pump at a lower speed."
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
