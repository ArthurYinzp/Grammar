import Foundation
import Testing
@testable import GrammarCore

/// A model stand-in: applies fixed replacements to whatever it's sent, records each request.
final class FakeCorrector: Corrector, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    let fixes: [(String, String)]
    var delay: Duration = .zero
    /// Inputs containing this get a reply the similarity guard rejects.
    var garbageIfContains: String?
    var failFatally = false

    init(_ fixes: [(String, String)]) { self.fixes = fixes }

    var calls: [String] { lock.withLock { _calls } }

    func correct(_ text: String, system: String) async throws -> ModelReply {
        lock.withLock { _calls.append(text) }
        if failFatally { throw ModelFailure(message: "bad key", fatal: true) }
        if delay > .zero { try await Task.sleep(for: delay) }
        if let g = garbageIfContains, text.contains(g) {
            return ModelReply(text: "Sure! Here is a completely different answer to your question.", truncated: false)
        }
        var out = text
        for (a, b) in fixes { out = out.replacingOccurrences(of: a, with: b) }
        return ModelReply(text: out, truncated: false)
    }
}

private let fixes = [("We was", "We were"), ("tomorow", "tomorrow"), ("dont", "don't"), ("teh", "the")]

@Suite struct GrammarRuleBackstopTests {
    @Test func modalAndDoSupportTakeTheBaseVerb() {
        #expect(GrammarRules.apply(to: "I will went home tomorrow") == "I will go home tomorrow")
        #expect(GrammarRules.apply(to: "Could she saw it?") == "Could she see it?")
        #expect(GrammarRules.apply(to: "Did you went home?") == "Did you go home?")
        #expect(GrammarRules.apply(to: "I will go home tomorrow.") == "I will go home tomorrow.")
        #expect(GrammarRules.apply(to: "I went home.") == "I went home.")
        #expect(GrammarRules.apply(to: "Will went home early.") == "Will went home early.")
        #expect(GrammarRules.apply(to: "The will left by my grandfather.") == "The will left by my grandfather.")
    }

    @Test func catchesTheErrorWhenTheModelReturnsUnchanged() async throws {
        let text = "I will went home tomorrow"
        let pipeline = try await CheckPipeline(client: FakeCorrector([])).check(text)
        #expect(Diff.apply(pipeline.edits, to: text) == "I will go home tomorrow")
    }

    @Test func stillProtectsCodeTokens() async throws {
        let text = "Use `will went` as the example."
        let result = try await CheckPipeline(client: FakeCorrector([])).check(text)
        #expect(result.edits.isEmpty)
    }
}

@Suite struct CheckPipelineTests {
    let text = "Hi team. We was able to move most services. See you tomorow.\n\nI dont know teh answer yet. Ask me later."

    @Test func sentencesCoverParagraph() {
        let ns = text as NSString
        let paras = ParagraphSplitter.paragraphs(in: text)
        let s = SentenceSplitter.sentences(in: ns, range: paras[0]).map { ns.substring(with: $0) }
        #expect(s == ["Hi team.", "We was able to move most services.", "See you tomorow."])
    }

    @Test func coldCacheSendsWholeParagraphs() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        let r = try await pipe.check(text)
        #expect(r.edits == [Edit(range: NSRange(location: 12, length: 3), original: "was", replacement: "were"),
                            Edit(range: NSRange(location: 52, length: 7), original: "tomorow", replacement: "tomorrow"),
                            Edit(range: NSRange(location: 64, length: 4), original: "dont", replacement: "don't"),
                            Edit(range: NSRange(location: 74, length: 3), original: "teh", replacement: "the")])
        #expect(r.complete && r.requests == 2)
        // With an empty cache each paragraph goes as one request, as in the hotkey check.
        #expect(fake.calls == ParagraphSplitter.paragraphs(in: text).map { (text as NSString).substring(with: $0) })
        #expect(Diff.apply(r.edits, to: text)
                == "Hi team. We were able to move most services. See you tomorrow.\n\nI don't know the answer yet. Ask me later.")
    }

    @Test func sameTextComesFromCache() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        let first = try await pipe.check(text)
        let again = try await pipe.check(text)
        #expect(again.requests == 0)
        #expect(again.edits == first.edits)
        #expect(fake.calls.count == 2)
    }

    @Test func editedSentenceIsTheOnlyRequest() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        _ = try await pipe.check(text)
        // The user adds an emoji line above and edits the middle sentence.
        let edited = "👋\n" + text.replacingOccurrences(of: "most services", with: "most of teh services")
        let r = try await pipe.check(edited)
        #expect(r.requests == 1)
        #expect(fake.calls.last == "We was able to move most of teh services.")
        #expect(Diff.apply(r.edits, to: edited)
                == "👋\nHi team. We were able to move most of the services. See you tomorrow.\n\nI don't know the answer yet. Ask me later.")
        // UTF-16 ranges: the emoji is two units.
        let e = try #require(r.edits.first { $0.original == "tomorow" })
        #expect((edited as NSString).substring(with: e.range) == "tomorow")
    }

    @Test func fixAcrossSentencesIsCachedAsOneUnit() async throws {
        let fake = FakeCorrector([("home. And then", "home, and then")])
        let pipe = CheckPipeline(client: fake)
        let t = "I went home. And then I slept. It was late."
        let r = try await pipe.check(t)
        #expect(Diff.apply(r.edits, to: t) == "I went home, and then I slept. It was late.")
        let again = try await pipe.check(t)
        #expect(again.requests == 0)
        #expect(again.edits == r.edits)
        // Editing the untouched last sentence sends only that one.
        let t2 = "I went home. And then I slept. It was very late."
        let r2 = try await pipe.check(t2)
        #expect(r2.requests == 1 && fake.calls.last == "It was very late.")
        #expect(Diff.apply(r2.edits, to: t2) == "I went home, and then I slept. It was very late.")
    }

    @Test func boundaryFixJoinsTheSentencesInTheCache() async throws {
        let fake = FakeCorrector([("home. And then", "home, and then")])
        let pipe = CheckPipeline(client: fake)
        _ = try await pipe.check("I went home. And then I slept. It was late.")
        // Editing the second half of the join sends both sentences, not the first one's half alone.
        let t = "I went home. And then I slept well. It was late."
        let r = try await pipe.check(t)
        #expect(r.requests == 1 && fake.calls.last == "I went home. And then I slept well.")
        #expect(Diff.apply(r.edits, to: t) == "I went home, and then I slept well. It was late.")
    }

    @Test func rejectedReplyIsRemembered() async throws {
        let fake = FakeCorrector(fixes)
        fake.garbageIfContains = "services"
        let pipe = CheckPipeline(client: fake)
        let t = "We was able to move most services. See you tomorow."
        let r = try await pipe.check(t)
        #expect(r.edits.isEmpty && r.rejectedChunks == 1)
        let again = try await pipe.check(t)
        #expect(again.requests == 0 && again.rejectedChunks == 1)
        // A changed sentence gets a new chance on its own.
        let t2 = "We was able to move most services. See you tomorow, ok."
        let r2 = try await pipe.check(t2)
        #expect(r2.requests == 1 && r2.rejectedChunks == 1)
        #expect(Diff.apply(r2.edits, to: t2) == "We was able to move most services. See you tomorrow, ok.")
    }

    @Test func cursorParagraphGoesFirst() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        let t = "First one here.\n\nSecond one here.\n\nThird one here."
        let cursor = (t as NSString).range(of: "Third").location + 3
        _ = try await pipe.check(t, scope: .init(cursor: cursor))
        #expect(fake.calls == ["Third one here.", "Second one here.", "First one here."])
    }

    @Test func cursorRunGoesFirstInsideParagraph() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        let t = "One is here. Two is here. Three is here."
        _ = try await pipe.check(t)
        let t2 = "One is now here. Two is here. Three is now here."
        let cursor = (t2 as NSString).length
        _ = try await pipe.check(t2, scope: .init(cursor: cursor))
        #expect(fake.calls.suffix(2) == ["Three is now here.", "One is now here."])
    }

    @Test func visibleRangeAndLengthCapDefer() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        let t = "First one here.\n\nSecond one here.\n\nThird one here."
        let r = try await pipe.check(t, scope: .init(visible: NSRange(location: 0, length: 5)))
        #expect(fake.calls == ["First one here."] && r.deferredChunks == 2)
        let capped = try await CheckPipeline(client: FakeCorrector(fixes)).check(t, scope: .init(maxLength: 20))
        #expect(capped.deferredChunks == 2)
        let all = try await CheckPipeline(client: FakeCorrector(fixes)).check(t, scope: .init(cursor: 3, maxLength: .max))
        #expect(all.deferredChunks == 0 && all.covered.count == 3)
    }

    @Test func settingsChangeUsesCacheVariantDoesNot() async throws {
        let fake = FakeCorrector([("dont", "don't"), ("color", "colour")])
        let pipe = CheckPipeline(client: fake)
        let t = "I dont like this color."
        let full = try await pipe.check(t)
        #expect(full.edits.count == 1)  // the US/UK respelling is dropped either way
        await pipe.setOptions(CheckOptions(level: .grammar, casual: true))
        let casual = try await pipe.check(t)
        #expect(casual.requests == 0)
        await pipe.setOptions(CheckOptions(variant: .uk))
        let uk = try await pipe.check(t)
        #expect(uk.requests == 1)  // a different prompt: new model answers
        await pipe.setClient(FakeCorrector(fixes))
        #expect(await pipe.cachedCount == 0)
    }

    @Test func fatalErrorStopsTheCheck() async {
        let fake = FakeCorrector(fixes)
        fake.failFatally = true
        await #expect(throws: ModelFailure.self) { try await CheckPipeline(client: fake).check(text) }
    }

    @Test func cacheEvictsLeastRecentlyUsed() {
        var c = CheckPipeline.Cache()
        for i in 0..<10 { c.set(.init(prompt: PromptChoice(), text: "s\(i)"), .rejected, capacity: 8) }
        #expect(c.count <= 8)
        #expect(c.get(.init(prompt: PromptChoice(), text: "s9")) != nil)
        #expect(c.get(.init(prompt: PromptChoice(), text: "s0")) == nil)
    }

    /// The model joined two sentences ("product. Like" → "product like"); each sentence's half is cached on its
    /// own. Once the second sentence changes, the cached first half must not drop the period alone.
    @Test func joinedSentencesAreCachedAsOneUnit() async throws {
        let first = "Reply with your product. Like the ones you likes."
        let fake = FakeCorrector([("product. Like the ones you likes.", "product like the ones you like.")])
        let pipe = CheckPipeline(client: fake)
        let r1 = try await pipe.check(first)
        #expect(Diff.apply(r1.edits, to: first) == "Reply with your product like the ones you like.")
        // Editing the second sentence sends both again: the join was one fix.
        let second = "Reply with your product. Like the ones you like."
        let r2 = try await pipe.check(second)
        #expect(fake.calls.last == second)
        #expect(r2.edits.isEmpty)
    }

    /// The cache holds a sentence whose correction dropped its period (a reply from before the join rule,
    /// or a split it doesn't catch): with the next sentence as written, the period comes back.
    @Test func cachedHalfOfAJoinKeepsTheSentenceEnd() async throws {
        let fake = FakeCorrector([("Reply with your product.", "Reply with your product")])
        let pipe = CheckPipeline(client: fake)
        // Cached alone ("Reply with your product." → without its period): judged style-only, so seed directly.
        await pipe.seed("Reply with your product.", "Reply with your product")
        let text = "Reply with your product. Like the ones you like."
        let r = try await pipe.check(text)
        #expect(fake.calls == ["Like the ones you like."])
        #expect(r.edits.isEmpty)
    }

    /// The model dropped a period without joining (no lowercase start): the guard keeps it, in the same pass
    /// and once the sentence is cached alone.
    @Test func droppedPeriodWithoutJoinIsPutBack() async throws {
        let first = "Reply with your product. Like the ones you likes."
        let fake = FakeCorrector([(first, "Reply with your product Like the ones you like.")])
        let pipe = CheckPipeline(client: fake)
        let r1 = try await pipe.check(first)
        #expect(Diff.apply(r1.edits, to: first) == "Reply with your product. Like the ones you like.")
        let second = "Reply with your product. Like the ones you like."
        let r2 = try await pipe.check(second)
        #expect(r2.edits.isEmpty)
    }

    /// A dropped period is never cached: a later reply that lowercases the next sentence can't turn it into
    /// a join the model never proposed.
    @Test func droppedPeriodIsNotCached() async throws {
        let fake = FakeCorrector([("We left early. Then Mary came.", "We left early Then Mary came."),
                                  ("Then Mary came hom.", "then Mary came home.")])
        let pipe = CheckPipeline(client: fake)
        _ = try await pipe.check("We left early. Then Mary came.")
        let t = "We left early. Then Mary came hom."
        let r = try await pipe.check(t)
        #expect(fake.calls.last == "Then Mary came hom.")
        #expect(Diff.apply(r.edits, to: t) == "We left early. Then Mary came home.")
    }

    /// While typing, the word the caret sits right after may be half typed: no fix touches it.
    @Test func wordBeingTypedGetsNoFix() async throws {
        let text = "We was here. Reply with your Li"
        let fake = FakeCorrector([("We was", "We were"), ("your Li", "your Lie.")])
        let pipe = CheckPipeline(client: fake)
        let caret = (text as NSString).length
        let typing = try await pipe.check(text, scope: .init(cursor: caret, typing: true))
        #expect(Diff.apply(typing.edits, to: text) == "We were here. Reply with your Li")
        // ⌃⌥G (not typing) fixes it.
        let hotkey = try await pipe.check(text, scope: .init(cursor: caret))
        #expect(Diff.apply(hotkey.edits, to: text) == "We were here. Reply with your Lie.")
        // Caret after a space: the word is done.
        let done = text + " "
        let after = try await CheckPipeline(client: FakeCorrector([("your Li", "your Lie.")]))
            .check(done, scope: .init(cursor: (done as NSString).length, typing: true))
        #expect(Diff.apply(after.edits, to: done) == "We was here. Reply with your Lie. ")
    }

    @Test func wordBeingTypedRange() {
        let ns = "Hi teh wor" as NSString
        #expect(SentenceSplitter.wordBeingTyped(in: ns, caret: 10) == NSRange(location: 7, length: 3))
        #expect(SentenceSplitter.wordBeingTyped(in: ns, caret: 6) == NSRange(location: 3, length: 3))
        #expect(SentenceSplitter.wordBeingTyped(in: ns, caret: 5) == nil)  // inside "teh"
        #expect(SentenceSplitter.wordBeingTyped(in: ns, caret: 7) == nil)  // after a space
        #expect(SentenceSplitter.wordBeingTyped(in: ns, caret: 0) == nil)
    }

    @Test func keepingSentenceEnd() {
        let keep = SentenceSplitter.keepingSentenceEnd
        // Dropped period, next sentence as written: put back.
        #expect(keep("Reply with your product.", "Reply with your product", "Like it.", "Like it.") == "Reply with your product.")
        #expect(keep("Is it yours?", "Is it yours", "Send it.", "Send it.") == "Is it yours?")
        #expect(keep("I went home.", "I went home,", "And slept.", "And slept.") == "I went home.")
        // Other fixes in the sentence stay.
        #expect(keep("We was here.", "We were here", "Then left.", "Then left.") == "We were here.")
        // A real join: the next sentence's start changed too.
        #expect(keep("I went home.", "I went home,", "and slept.", "And slept.") == "I went home,")
        #expect(keep("Reply with your product.", "Reply with your product", "Like it.", "like it.") == "Reply with your product")
        // The next sentence starts with a quote or bracket: its first letter decides.
        #expect(keep("He left.", "He left,", "\"Like that,\" she said.", "\"like that,\" she said.") == "He left,")
        #expect(keep("He left.", "He left", "(Like that.)", "(Like that.)") == "He left.")
        // Nothing dropped, or nothing to put back.
        #expect(keep("Hi team.", "Hi, team.", "We met.", "We met.") == "Hi, team.")
        #expect(keep("See you", "See you.", "Bye.", "Bye.") == "See you.")
    }
}

/// Collects scheduler updates for tests.
actor UpdateLog {
    var updates: [CheckScheduler.Update] = []
    func add(_ u: CheckScheduler.Update) { updates.append(u) }
    func done() -> [CheckScheduler.Update] { updates.filter(\.done) }

    /// Waits until `count` passes finished (or ~2 s).
    func waitForDone(_ count: Int = 1) async -> [CheckScheduler.Update] {
        for _ in 0..<200 {
            if done().count >= count { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }
}

@Suite struct CheckSchedulerTests {
    @Test func debounceChecksOnlyTheLastText() async {
        let fake = FakeCorrector(fixes)
        let log = UpdateLog()
        let s = CheckScheduler(pipeline: CheckPipeline(client: fake), delay: .milliseconds(80)) { u in
            Task { await log.add(u) }
        }
        await s.textChanged("We")
        await s.textChanged("We was")
        await s.textChanged("We was here.")
        let done = await log.waitForDone()
        #expect(done.count == 1)
        #expect(done.first?.text == "We was here.")
        #expect(fake.calls == ["We was here."])
        #expect(done.first.map { Diff.apply($0.result!.edits, to: $0.text) } == "We were here.")
    }

    @Test func editingTheSentenceInFlightCancelsIt() async throws {
        let fake = FakeCorrector(fixes)
        fake.delay = .milliseconds(400)
        let log = UpdateLog()
        let s = CheckScheduler(pipeline: CheckPipeline(client: fake), delay: .milliseconds(10)) { u in
            Task { await log.add(u) }
        }
        await s.textChanged("We was here.")
        // Wait until the request is in flight (a fixed sleep raced with the rest of the suite under load).
        for _ in 0..<200 where fake.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
        await s.textChanged("We was there.")
        let done = await log.waitForDone()
        try await Task.sleep(for: .milliseconds(100))
        let all = await log.done()
        #expect(all.count == 1 && done.first?.text == "We was there.")
        #expect(fake.calls == ["We was here.", "We was there."])
    }

    @Test func requestForUnchangedTextFinishesAndIsCached() async throws {
        let fake = FakeCorrector(fixes)
        fake.delay = .milliseconds(200)
        let pipe = CheckPipeline(client: fake)
        let log = UpdateLog()
        let s = CheckScheduler(pipeline: pipe, delay: .milliseconds(10)) { u in Task { await log.add(u) } }
        await s.textChanged("We was here.\n\nSee you tomorow.")
        try await Task.sleep(for: .milliseconds(80))  // first paragraph in flight
        // A new paragraph after it: the first request is still useful.
        await s.textChanged("We was here.\n\nSee you tomorow.\n\nI dont know.")
        let done = await log.waitForDone()
        #expect(done.count == 1)
        #expect(fake.calls.filter { $0 == "We was here." }.count == 1)
        #expect(done.first.map { Diff.apply($0.result!.edits, to: $0.text) }
                == "We were here.\n\nSee you tomorrow.\n\nI don't know.")
    }

    @Test func cancelDropsResults() async throws {
        let fake = FakeCorrector(fixes)
        fake.delay = .milliseconds(200)
        let log = UpdateLog()
        let s = CheckScheduler(pipeline: CheckPipeline(client: fake), delay: .milliseconds(10)) { u in
            Task { await log.add(u) }
        }
        await s.textChanged("We was here.")
        try await Task.sleep(for: .milliseconds(60))
        await s.cancel()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await log.updates.isEmpty)
    }

    @Test func failureIsReported() async {
        let fake = FakeCorrector(fixes)
        fake.failFatally = true
        let log = UpdateLog()
        let s = CheckScheduler(pipeline: CheckPipeline(client: fake), delay: .milliseconds(10)) { u in
            Task { await log.add(u) }
        }
        await s.checkNow("We was here.")
        let done = await log.waitForDone()
        #expect(done.first?.error == "bad key")
    }
}

/// Counts how many requests are in flight at once.
final class ConcurrencyProbe: Corrector, @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0
    private(set) var peak = 0
    let inner: FakeCorrector

    init(_ inner: FakeCorrector) { self.inner = inner }

    func correct(_ text: String, system: String) async throws -> ModelReply {
        lock.withLock { now += 1; peak = max(peak, now) }
        defer { lock.withLock { now -= 1 } }
        try await Task.sleep(for: .milliseconds(20))
        return try await inner.correct(text, system: system)
    }
}

@Suite struct ParallelRequestTests {
    /// 12 paragraphs, each with errors, some with a sentence that fails. No sentence is in two paragraphs: with one
    /// lane the second would come from the cache, with more it may already be on its way as part of its paragraph.
    static let text = (0..<12).map { "Paragraph \($0): we was late. See you tomorow at \($0)." + ($0 % 5 == 0 ? " Bad one here \($0)." : "") }
        .joined(separator: "\n")

    @Test func sameEditsAndPartialsWithMoreLanes() async throws {
        var results: [CheckPipeline.Result] = []
        var partialCovers: [[[NSRange]]] = []
        var peaks: [Int] = []
        for lanes in [1, 4] {
            let fake = FakeCorrector([("we was", "we were"), ("tomorow", "tomorrow")])
            fake.garbageIfContains = "Bad one"
            let probe = ConcurrencyProbe(fake)
            let pipe = CheckPipeline(client: probe)
            await pipe.setMaxConcurrentRequests(lanes)
            let log = PartialLog()
            let cursor = (Self.text as NSString).range(of: "Paragraph 7").location
            let r = try await pipe.check(Self.text, scope: .init(cursor: cursor)) { log.add($0.covered) }
            results.append(r)
            partialCovers.append(log.all)
            peaks.append(probe.peak)
            // Each paragraph went to the model once.
            #expect(fake.calls.count == 12, "\(lanes): \(fake.calls)")
        }
        #expect(results[0] == results[1])
        #expect(partialCovers[0] == partialCovers[1])
        #expect(results[0].rejectedChunks == 3)
        #expect(peaks == [1, 4])
    }

    @Test func longParagraphsStayInsideTheTokenBudget() async throws {
        // Four 3000-character paragraphs: at most two fit an 8192-token pool by the worst-case cost (2n + 300 each
        // is 6300, so only one); short ones go four at a time.
        let long = (0..<4).map { i in String(repeating: "We was here \(i). ", count: 200).prefix(3000) }.joined(separator: "\n")
        let probe = ConcurrencyProbe(FakeCorrector([]))
        let pipe = CheckPipeline(client: probe)
        await pipe.setMaxConcurrentRequests(4)
        _ = try await pipe.check(long)
        #expect(probe.peak == 1)
        let wide = ConcurrencyProbe(FakeCorrector([]))
        let pipe2 = CheckPipeline(client: wide)
        await pipe2.setMaxConcurrentRequests(4, tokenBudget: 4 * 6400)
        _ = try await pipe2.check(long)
        #expect(wide.peak == 4)
    }

    @Test func aRejectedReplyKeepsAGoodCachedSentence() async throws {
        // Paragraph 2 is started ahead as a whole while paragraph 1 caches the sentence they share; paragraph
        // 2's reply is rejected (its other sentence), and must not wipe that sentence's correction.
        let text = "See you tomorow. Line one.\nSee you tomorow. Bad one here."
        let fake = FakeCorrector([("tomorow", "tomorrow")])
        fake.garbageIfContains = "Bad one"
        let pipe = CheckPipeline(client: fake)
        await pipe.setMaxConcurrentRequests(4)
        _ = try await pipe.check(text)
        let again = try await pipe.check("See you tomorow.")
        #expect(again.requests == 0)
        #expect(again.edits.count == 1)
    }

    @Test func stopCancelsRequestsStartedAhead() async throws {
        let fake = FakeCorrector([])
        fake.delay = .milliseconds(50)
        let pipe = CheckPipeline(client: fake)
        await pipe.setMaxConcurrentRequests(4)
        let control = PassControl()
        let task = Task { try await pipe.check(Self.text, control: control) { _ in control.stop() } }
        await #expect(throws: CancellationError.self) { try await task.value }
        // The first paragraph and up to three started ahead; nothing after the stop.
        #expect(fake.calls.count <= 4)
    }
}

final class PartialLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [[NSRange]] = []
    func add(_ r: [NSRange]) { lock.withLock { items.append(r) } }
    var all: [[NSRange]] { lock.withLock { items } }
}

/// Code blocks inside prose are protected: never sent, never edited (`CodeDetector.blocks`).
@Suite struct CodeBlockPipelineTests {
    static let code = "func check(text: String) -> Bool {\n    let result = engine.run(text)\n    guard result.ok else { return false }\n    return true\n}"
    static let prose = "I dont know teh answer yet."
    static let text = prose + "\n\n" + code + "\n\n" + "We was late tomorow."

    @Test func codeParagraphIsNeverSent() async throws {
        let fake = FakeCorrector(fixes)
        let r = try await CheckPipeline(client: fake).check(Self.text)
        #expect(fake.calls == [Self.prose, "We was late tomorow."])
        #expect(r.protectedChunks == 4 && r.complete)  // one paragraph per code line (`}` alone isn't one)
        let ns = Self.text as NSString
        let codeRange = ns.range(of: Self.code)
        #expect(r.edits.allSatisfy { NSIntersectionRange($0.range, codeRange).length == 0 })
        #expect(r.edits.count >= 3)
    }

    @Test func editsInsideABlockAreDropped() async throws {
        // The model "fixes" a word inside the code too: dropped.
        let fake = FakeCorrector(fixes + [("engine", "teh engine")])
        let r = try await CheckPipeline(client: fake).check(Self.text)
        let codeRange = (Self.text as NSString).range(of: Self.code)
        #expect(r.edits.allSatisfy { NSIntersectionRange($0.range, codeRange).length == 0 })
    }

    @Test func protectTokensOffSendsEverything() async throws {
        let fake = FakeCorrector(fixes)
        let pipe = CheckPipeline(client: fake)
        await pipe.setOptions(CheckOptions(protectTokens: false))
        let r = try await pipe.check(Self.text)
        #expect(fake.calls.count == 6 && r.protectedChunks == 0)
    }

    @Test func aSelectionSkipsBlockDetection() async throws {
        let fake = FakeCorrector(fixes)
        let r = try await CheckPipeline(client: fake).check(Self.code, scope: .init(maxLength: .max, protectBlocks: false))
        #expect(fake.calls.count == 4 && r.protectedChunks == 0)
    }

    @Test func allCodeFieldIsAllProtected() async throws {
        let fake = FakeCorrector(fixes)
        let r = try await CheckPipeline(client: fake).check(Self.code + "\n\n" + Self.code)
        #expect(fake.calls.isEmpty && r.edits.isEmpty && r.protectedChunks == r.totalChunks && r.totalChunks == 8)
    }

    @Test func proseAroundABlockIsStillChecked() async throws {
        let fake = FakeCorrector(fixes)
        let r = try await CheckPipeline(client: fake).check(Self.text)
        #expect(fake.calls == [Self.prose, "We was late tomorow."])
        let codeRange = (Self.text as NSString).range(of: Self.code)
        #expect(r.edits.allSatisfy { NSIntersectionRange($0.range, codeRange).length == 0 })
        let sel = try await CheckPipeline(client: FakeCorrector(fixes)).check(Self.code, scope: .init(maxLength: .max, protectBlocks: false))
        #expect(sel.skippedChunks == 0)
    }

    @Test func languageGateBlanksBlocks() {
        let blanked = LanguageGate.blanked(Self.text, extra: CodeDetector.blocks(in: Self.text)) as String
        #expect(!blanked.contains("engine"))
        #expect(blanked.contains("answer"))
    }

    @Test func reconcileClearsFixesWhenABlockAppears() async throws {
        // The user pastes code under a fix: the next pass covers the paragraph with no edit there.
        let fake = FakeCorrector(fixes)
        let before = "I dont know teh answer yet.\n\nteh engine = run(text)"
        let r1 = try await CheckPipeline(client: fake).check(before)
        var list = FixList(text: before, edits: r1.edits)
        #expect(list.pendingCount >= 2)
        let after = before + "\n" + Self.code
        let r2 = try await CheckPipeline(client: FakeCorrector(fixes)).check(after)
        _ = list.textEdited(try #require(TextChange.between(before, after)))
        list.reconcile(edits: r2.edits, covered: r2.covered)
        let codeStart = (after as NSString).range(of: Self.code).location
        #expect(list.fixes.allSatisfy { $0.edit.range.location < codeStart })
    }
}
