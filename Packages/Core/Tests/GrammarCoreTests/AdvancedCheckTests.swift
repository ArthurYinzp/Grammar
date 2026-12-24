import Foundation
import Testing
@testable import GrammarCore

@Suite struct AdvancedReplyTests {
    @Test func parsesFixesAndRate() throws {
        let raw = """
        ```json
        {"fixes":[{"original":"a lot of","replacement":"many","type":"Academic","reason":"Too informal."},
                  {"original":"Although the draft was long, it repeated the same point twice and still left the main result unclear at the end.",
                   "replacement":"The draft repeated one point and left the main result unclear.","type":"long_sentence","reason":"Too long."},
                  {"original":"x","replacement":"y","type":"spelling","reason":"unknown type"},
                  {"original":"实验","replacement":"experiment","type":"translation"}],
         "ai_rate":{"score":"72","sentences":["Moreover, it matters."]}}
        ```
        """
        let r = try #require(AdvancedReply.parse(raw))
        #expect(r.items.map(\.kind) == [.academic, .longSentence, .translation])
        #expect(r.items[2].reason.isEmpty)
        #expect(r.aiScore == 72 && r.aiSentences == ["Moreover, it matters."])
        #expect(AdvancedReply.parse("not json") == nil)
        #expect(AdvancedReply.parse(#"{"fixes":[],"ai_rate":{"score":140}}"#)?.aiScore == 100)
    }
}

@Suite struct AdvancedLocateTests {
    private func reply(_ items: [(String, String, AdvancedFixKind)], score: Int? = nil, sentences: [String] = []) -> AdvancedReply {
        AdvancedReply(items: items.map { .init(original: $0.0, replacement: $0.1, kind: $0.2, reason: "") },
                      aiScore: score, aiSentences: sentences)
    }

    @Test func translatesChineseInsideEnglish() {
        let text = "We ran the 实验 twice before the deadline last week."
        let fixes = AdvancedCheck.locate(reply([("实验", "experiment", .translation)]), in: text,
                                         protected: ProtectedTokens.ranges(in: text))
        #expect(fixes.count == 1)
        #expect(Diff.apply(fixes.map(\.edit), to: text) == "We ran the experiment twice before the deadline last week.")
        #expect(fixes[0].kind.category == .translation && !fixes[0].reason.isEmpty)
    }

    @Test func translatesMixedChineseSentenceAsAWhole() {
        let text = "今天meeting讨论了project的timeline。"
        let translated = "Today's meeting discussed the project timeline."
        let fixes = AdvancedCheck.locate(reply([(text, translated, .translation)]), in: text,
                                         protected: ProtectedTokens.ranges(in: text))
        #expect(fixes.count == 1)
        #expect(Diff.apply(fixes.map(\.edit), to: text) == translated)
        #expect(fixes[0].edit.original == text)
    }

    @Test func longSentenceSplitsAndMapsToClarity() {
        let text = "Although the draft was long, it repeated the same point twice and still left the main result unclear at the end."
        let fix = reply([(text, "The draft repeated one point and left the main result unclear.", .longSentence)])
        let fixes = AdvancedCheck.locate(fix, in: text)
        #expect(fixes.count == 1)
        #expect(fixes[0].kind == .longSentence && fixes[0].kind.category == .clarity)
        #expect(Diff.apply(fixes.map(\.edit), to: text) == "The draft repeated one point and left the main result unclear.")
        #expect(!fixes[0].reason.isEmpty)
    }

    @Test func rejectsWhatIsntVerified() {
        let text = "The thing is that the thing works. Visit https://example.com today for the details."
        let p = ProtectedTokens.ranges(in: text)
        let r = reply([
            ("thing", "matter", .academic),                      // occurs twice: no unique place
            ("is missing", "x", .clarity),                       // not in the text
            ("https://example.com", "the site", .clarity),       // protected
            ("works", "工作", .clarity),                          // adds Chinese
            ("today", "today", .grammar),                        // no change
            ("Visit", "visit", .translation),                    // a translation must replace Chinese
        ])
        #expect(AdvancedCheck.locate(r, in: text, protected: p).isEmpty)
    }

    @Test func firstOfOverlappingFixesWins() {
        let text = "It is really a big problem for a lot of people in the city."
        let fixes = AdvancedCheck.locate(reply([("a lot of people", "many people", .academic),
                                                ("lot of", "number of", .academic),
                                                ("really a big", "a serious", .academic)]), in: text)
        #expect(fixes.map(\.edit.original) == ["really a big", "a lot of people"])
    }

    @Test func foldsCurlyQuotes() {
        let text = "We don\u{2019}t know if it\u{2019}s ready for the review yet."
        let fixes = AdvancedCheck.locate(reply([("don't know", "do not know", .academic)]), in: text)
        #expect(fixes.count == 1 && fixes[0].edit.original == "don\u{2019}t know")
    }

    @Test func rejectsFactChangingModelEdits() {
        let text = "On Monday, the rate rose 5% in 2024 and the result was confirmed (Smith, 2024)."
        let fixes = AdvancedCheck.locate(reply([
            ("rose 5%", "rose 6%", .grammar),
            ("Monday", "Tuesday", .clarity),
            ("confirmed (Smith, 2024)", "confirmed (Jones, 2024)", .clarity),
        ]), in: text)
        #expect(fixes.isEmpty)
    }

    @Test func englishGate() {
        #expect(AdvancedCheck.isEnglish("We ran the 实验 twice before the deadline last week."))
        #expect(!AdvancedCheck.isEnglish("我们上周在截止日期前做了两次实验。"))
        #expect(!AdvancedCheck.isEnglish("Ich habe morgen leider keine Zeit für das Meeting mit dem Team."))
        #expect(!AdvancedCheck.isEnglish("今天meeting很成功，大家都很满意。"))
        #expect(AdvancedCheck.isTranslationCandidate("今天meeting很成功，大家都很满意。"))
        #expect(AdvancedCheck.isTranslationCandidate("我们上周在截止日期前做了两次实验。"))
        #expect(!AdvancedCheck.isTranslationCandidate("Ich habe morgen leider keine Zeit für das Meeting mit dem Team."))
        #expect(!AdvancedCheck.isTranslationCandidate("今日はmeetingの準備をします。"))
    }

    @Test func aRateNeedsAScore() {
        let long = String(repeating: "Moreover, the results are significant in many ways. ", count: 4)
        let r = AdvancedCheck.rate(reply([], score: 80, sentences: ["Moreover, the results are significant in many ways."]), in: long)
        #expect(r?.score == 80 && r?.sentences.isEmpty == true)  // the quote occurs 4 times: not placed
        #expect(AdvancedCheck.rate(reply([], score: 80), in: "Too short.")?.score == 80)
        let combined = AIRate.combined([AIRate(score: 80, weight: 300), AIRate(score: 20, weight: 100)])
        #expect(combined?.score == 65 && combined?.weight == 400)
        #expect(AIRate.combined([]) == nil)
    }
}

/// Answers with a fixed reply per paragraph and counts requests.
final class FakeReviewer: JSONCompleting, @unchecked Sendable {
    let lock = NSLock()
    var replies: [String: String]
    var calls: [String] = []
    var users: [String] = []
    var status: Int?

    init(_ replies: [String: String], status: Int? = nil) {
        self.replies = replies
        self.status = status
    }

    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
        let text: String
        if let start = user.range(of: "<text>"), let end = user.range(of: "</text>", options: .backwards),
           start.upperBound <= end.lowerBound {
            text = String(user[start.upperBound..<end.lowerBound])
        } else {
            text = user
        }
        let reply: String? = lock.withLock {
            calls.append(text)
            users.append(user)
            return replies[text]
        }
        #expect(json && system == AdvancedCheck.system)
        if let status { throw ModelFailure(message: "HTTP \(status)", fatal: true) }
        return ModelReply(text: reply ?? #"{"fixes":[],"ai_rate":{"score":10,"sentences":[]}}"#, truncated: false)
    }
}

@Suite struct AdvancedCheckerTests {
    let first = "We ran the 实验 twice before the deadline last week, and it was really a big deal for the team."
    let german = "Ich habe morgen leider keine Zeit für das Meeting mit dem Team."
    let second = "The results are fine."

    @Test func reviewsEnglishParagraphsAndCaches() async throws {
        let fake = FakeReviewer([first: #"{"fixes":[{"original":"实验","replacement":"experiment","type":"translation","reason":"English."},{"original":"really a big deal","replacement":"significant","type":"academic","reason":"Informal."}],"ai_rate":{"score":30,"sentences":[]}}"#])
        let checker = AdvancedChecker(client: fake)
        let text = first + "\n\n" + german + "\n\n" + second
        let r = try await checker.check(text)
        #expect(Set(fake.calls) == [first, second])
        #expect(r.sent == 2 && r.failed == 0 && r.covered.count == 2)
        #expect(r.fixes.map(\.kind) == [.translation, .academic])
        #expect(Diff.apply(r.fixes.map(\.edit), to: text).hasPrefix("We ran the experiment twice"))
        #expect(r.aiRate?.score == 26)  // both paragraphs, weighted by length
        // The same text again: nothing is sent.
        let again = try await checker.check(text)
        #expect(fake.calls.count == 2 && again.sent == 0 && again.fixes == r.fixes)
    }

    @Test func translatesAChineseParagraphWithAFewEnglishWords() async throws {
        let paragraph = "今天meeting很成功，大家都很满意。"
        let translated = "Today's meeting went very well, and everyone was very satisfied."
        let raw = #"{"fixes":[{"original":"今天meeting很成功，大家都很满意。","replacement":"Today's meeting went very well, and everyone was very satisfied.","type":"translation","reason":"Natural English translation."}],"ai_rate":{"score":0,"sentences":[]}}"#
        let fake = FakeReviewer([paragraph: raw])
        let r = try await AdvancedChecker(client: fake).check(paragraph)
        #expect(fake.calls == [paragraph])
        #expect(r.sent == 1 && r.fixes.count == 1)
        #expect(r.fixes[0].kind.category == .translation)
        #expect(Diff.apply(r.fixes.map(\.edit), to: paragraph) == translated)
    }

    @Test func chineseParagraphIsNotSentWhenTranslationIsOff() async throws {
        let paragraph = "今天meeting很成功，大家都很满意。"
        let fake = FakeReviewer([:])
        let checker = AdvancedChecker(client: fake, enabledKinds: [.grammar], includeAIRate: false)
        let r = try await checker.check(paragraph)
        #expect(fake.calls.isEmpty && r.sent == 0 && r.fixes.isEmpty)
    }

    @Test func onlyParagraphsWithinTheRange() async throws {
        let fake = FakeReviewer([:])
        let text = first + "\n\n" + second
        let r = try await AdvancedChecker(client: fake).check(text, within: NSRange(location: (first as NSString).length + 3, length: 4))
        #expect(fake.calls == [second] && r.covered.count == 1)
    }

    @Test func contextReachesTheModelAndSeparatesCacheEntries() async throws {
        let fake = FakeReviewer([:])
        let checker = AdvancedChecker(client: fake)
        let a = AdvancedPromptContext(variant: .uk, audience: "examiners", styleRules: ["e-mail -> email"],
                                      personalDictionary: ["Grammar"])
        let b = AdvancedPromptContext(variant: .us, audience: "customers")
        _ = try await checker.check(second, context: a)
        _ = try await checker.check(second, context: a)
        _ = try await checker.check(second, context: b)
        #expect(fake.calls.count == 2)
        var leveled = b
        leveled.level = .b2
        _ = try await checker.check(second, context: leveled)
        #expect(fake.calls.count == 3 && fake.users[2].contains("CEFR B2"))
        #expect(fake.users[0].contains("<writing_context>"))
        #expect(fake.users[0].contains("British English"))
        #expect(fake.users[0].contains("e-mail -> email"))
        #expect(fake.users[1].contains("American English"))
    }

    @Test func enabledKindsAreTheOnlyRequestedTypes() {
        let checker = AdvancedChecker(client: FakeReviewer([:]), enabledKinds: [.grammar], includeAIRate: false)
        #expect(checker.system.contains("\"grammar\""))
        #expect(!checker.system.contains("\"clarity\""))
        #expect(!checker.system.contains("\"ai_rate\""))
    }

    @Test func badKeyStopsTheReview() async {
        let checker = AdvancedChecker(client: FakeReviewer([:], status: 401))
        await #expect(throws: ModelFailure.self) { _ = try await checker.check(first) }
    }

    @Test func basicAndAdvancedChecksKeepTheirRolesOnOneParagraph() async throws {
        let basic = "She have two cats."
        let long = "Although the committee had reviewed the plans carefully over several weeks, it still needed "
            + "to discuss several important issues about funding, staffing, accessibility, and the final schedule "
            + "before it could make a decision that everyone could support."
        let split = "The committee reviewed the plans for several weeks. It still needed to resolve funding, staffing, "
            + "accessibility and scheduling before making a final decision."
        let text = basic + " " + long

        // Basic layer: Apple's role, represented by the normal pipeline.
        let basicModel = FakeCorrector([("She have two cats.", "She has two cats.")])
        let base = try await CheckPipeline(client: basicModel).check(text)
        var list = FixList(text: text, edits: base.edits)

        // Advanced layer: DeepSeek reviews the same paragraph. Its duplicate basic grammar is rejected by merge;
        // its non-overlapping long-sentence rewrite is kept.
        let raw = try JSONSerialization.data(withJSONObject: ["fixes": [
            ["original": "She have two cats", "replacement": "She has two cats", "type": "grammar", "reason": "Agreement."],
            ["original": long, "replacement": split, "type": "long_sentence", "reason": "Too long."],
        ], "ai_rate": ["score": 10, "sentences": []]])
        let reviewer = FakeReviewer([text: String(decoding: raw, as: UTF8.self)])
        let reviewed = try await AdvancedChecker(client: reviewer).check(text)
        list.mergeAdvanced(reviewed.fixes, checked: text, covered: reviewed.covered)

        #expect(list.fixes.map(\.source) == [.local, .advanced])
        #expect(list.fixes.map(\.category) == [.grammar, .clarity])
        #expect(list.fixes.last?.reason == "Too long.")
        #expect(list.fixes.last?.canAutoApply == false)
        #expect(list.applyAll() == "She has two cats. " + split)
    }
}

@Suite struct MergeAdvancedTests {
    let text = "He go to school every day and it is really a big deal for him."

    func advanced(_ original: String, _ replacement: String, _ kind: AdvancedFixKind = .academic, in t: String? = nil) -> AdvancedFix {
        let ns = (t ?? text) as NSString
        return AdvancedFix(edit: Edit(range: ns.range(of: original), original: original, replacement: replacement),
                           kind: kind, reason: "Why.")
    }

    @Test func addsNonOverlappingReviewFixesButKeepsBasicPriority() {
        let local = [Edit(range: NSRange(location: 3, length: 2), original: "go", replacement: "goes")]
        var list = FixList(text: text, edits: local)
        list.mergeAdvanced([advanced("really a big deal", "very important"), advanced("He go to school", "He attends school", .clarity)],
                           checked: text, covered: [NSRange(location: 0, length: (text as NSString).length)])
        #expect(list.fixes.map(\.source) == [.local, .advanced])
        #expect(list.fixes.map(\.category) == [.grammar, .academic])
        #expect(list.fixes[0].edit.replacement == "goes")
        #expect(list.fixes[1].reason == "Why.")
        #expect(list.current == 0)
    }

    @Test func laterBasicPassPromotesLocalOverPendingAdvanced() {
        let all = NSRange(location: 0, length: (text as NSString).length)
        var list = FixList(text: text, edits: [])
        list.mergeAdvanced([advanced("He go to school", "He attends school", .grammar)], checked: text, covered: [all])
        list.reconcile(edits: [Edit(range: NSRange(location: 3, length: 2), original: "go", replacement: "goes")],
                       covered: [all])
        #expect(list.fixes.count == 1)
        #expect(list.fixes[0].source == .local && list.fixes[0].edit.replacement == "goes")
    }

    @Test func pipelinePassesKeepReviewFixes() {
        var list = FixList(text: text, edits: [])
        let all = NSRange(location: 0, length: (text as NSString).length)
        list.mergeAdvanced([advanced("really a big deal", "very important")], checked: text, covered: [all])
        list.reconcile(edits: [Edit(range: NSRange(location: 3, length: 2), original: "go", replacement: "goes")], covered: [all])
        #expect(list.fixes.map(\.source) == [.local, .advanced])
        // A new review of the same text replaces its earlier fixes there.
        list.mergeAdvanced([], checked: text, covered: [all])
        #expect(list.fixes.map(\.source) == [.local])
    }

    @Test func skippedSpotsStayIgnored() {
        var list = FixList(text: text, edits: [Edit(range: NSRange(location: 3, length: 2), original: "go", replacement: "goes")])
        list.skip(at: 0)
        list.mergeAdvanced([advanced("He go to school", "He attends school", .clarity)], checked: text,
                           covered: [NSRange(location: 0, length: (text as NSString).length)])
        #expect(list.fixes.count == 1 && list.fixes[0].status == .skipped)
    }

    @Test func reviewOfOlderTextIsPlacedByQuote() {
        var list = FixList(text: text, edits: [Edit(range: NSRange(location: 3, length: 2), original: "go", replacement: "goes")])
        list.applyOne(at: 0)  // the text is now "He goes to …": the review was made for the old text
        let fix = advanced("really a big deal", "very important")
        list.mergeAdvanced([fix, advanced("He go to", "He walks to", .clarity)], checked: text, covered: [])
        let pending = list.fixes.filter { $0.status == .pending }
        #expect(pending.count == 1)
        #expect((list.text as NSString).substring(with: pending[0].edit.range) == "really a big deal")
        #expect(pending[0].edit.range.location == fix.edit.range.location + 2)
    }

    @Test func llmJSONNumberRejectsBooleansAndNonFiniteValues() {
        #expect(LLMJSON.number(NSNumber(value: true)) == nil)
        #expect(LLMJSON.number(NSNumber(value: false)) == nil)
        #expect(LLMJSON.number("NaN") == nil)
        #expect(LLMJSON.number("inf") == nil)
        #expect(LLMJSON.number(Double.infinity) == nil)
        #expect(LLMJSON.number(Double.nan) == nil)
        #expect(LLMJSON.number("82%") == 82)
        #expect(LLMJSON.number(NSNumber(value: 0.75)) == 0.75)
    }

    @Test func advancedCheckerDropsUnrequestedKinds() async throws {
        struct StubJSONClient: JSONCompleting {
            let reply: String
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                ModelReply(text: reply, truncated: false)
            }
        }
        let client = StubJSONClient(reply: #"{"fixes":[{"original":"He go to school","replacement":"He goes to school","type":"grammar","reason":"Subject-verb agreement."},{"original":"really a big deal","replacement":"very important","type":"clarity","reason":"More concise."}]}"#)
        let checker = AdvancedChecker(client: client, enabledKinds: [.grammar], includeAIRate: false)
        let res = try await checker.check("He go to school. That is really a big deal.")
        #expect(res.fixes.count == 1)
        #expect(res.fixes[0].kind == .grammar)
    }

    @Test func editFilterSentenceEndRespectsLeadingWhitespace() {
        let chunk = "   First sentence. Second sentence."
        let ns = chunk as NSString
        let range = ns.range(of: "Second")
        let edit = Edit(range: range, original: "Second", replacement: "second")
        let end = EditFilter.sentenceEndBeforeLowercasedStart(edit, in: chunk)
        #expect(end == ns.range(of: ".").location)
    }
}

import CryptoKit

@Suite struct AdvancedPromptFrozenTests {
    /// The advanced review's system prompt is frozen: repeated requests must keep the same prefix, and a prompt
    /// change must be deliberate and accompanied by an eval run.
    @Test func systemPromptUnchanged() {
        let hash = SHA256.hash(data: Data(AdvancedCheck.system.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "030e19302f9e4c90c2ecd0188d1744725b63d08852f6bcb97272a062080e4345")
        #expect(AdvancedCheck.system.contains("\"long_sentence\""))
        #expect(AdvancedCheck.system.contains("complex grammar problem"))
        #expect(AdvancedCheck.system.contains("whole sentence and its surrounding context"))
        #expect(AdvancedCheck.system.contains("embedded English words"))
    }
}
