import AppKit
@testable import GrammarChecks
import GrammarCore
import Testing
@testable import Grammar

/// A text field in memory.
final class FakeSurface: TextSurface {
    var value: String
    /// The app refuses every write.
    var readOnly = false
    /// The app takes only pastes.
    var takesOnlyPastes = false
    /// The app refuses writes once this many went in.
    var writesAccepted = Int.max
    /// The text changes on scroll, as LibreOffice's does, and Apply all may follow it.
    var followsScroll = false
    var followsSmallChangesInApplyAll: Bool { followsScroll }
    /// Runs after each write, as an app that scrolls or changes its text by itself.
    var onWritten: ((FakeSurface) -> Void)?
    /// `pasteOnly` of each accepted write.
    private(set) var writes: [Bool] = []
    var caret = NSRange(location: 0, length: 0)

    init(_ value: String) { self.value = value }

    let anchor = AXUIElementCreateApplication(getpid())
    var valueElements: [AXUIElement] { [] }
    var lifeElements: [AXUIElement] { [] }
    var placesCaretAfterReview: Bool { true }
    func text() -> String? { value }
    func selection() -> NSRange? { caret }
    func select(_ range: NSRange, in text: String) -> Bool { caret = range; return true }
    /// The app gives no text positions.
    var noBounds = false
    /// Every character is 10 pt wide, on one line.
    func bounds(_ range: NSRange, text: String) -> CGRect? {
        noBounds ? nil : CGRect(x: 10 * range.location, y: 20, width: 10 * range.length, height: 14)
    }
    func lineRects(_ range: NSRange, in text: String) -> [CGRect]? { bounds(range, text: text).map { [$0] } }
    func hasTextBounds(text: String, visible: NSRange?) -> Bool { true }
    func visibleCharacterRange() -> NSRange? { nil }
    func visibleFrame() -> CGRect? { CGRect(x: 0, y: 0, width: 5000, height: 60) }
    func frame() -> CGRect? { visibleFrame() }
    func isOneTextRun(_ range: NSRange, text: String) -> Bool { true }
    func replace(pid: pid_t, range: NSRange, original: String, replacement: String, expected: String,
                 pasteOnly: Bool, beforeKeystroke: () -> Void, heartbeat: () -> Void) -> WriteOutcome {
        let ns = value as NSString
        guard !readOnly, writes.count < writesAccepted, NSMaxRange(range) <= ns.length, ns.substring(with: range) == original else { return .failed }
        if takesOnlyPastes { beforeKeystroke() }
        value = ns.replacingCharacters(in: range, with: replacement)
        writes.append(pasteOnly)
        onWritten?(self)
        return .written
    }
    var textFollowsScroll: Bool { followsScroll }
    func carry(_ list: inout FixList, to now: String) -> [Int: Int]? { nil }
    func learnTextFollowsScroll() {}
    func owns(_ el: AXUIElement) -> Bool { CFEqual(el, anchor) }
    func isFocused(pid: pid_t) -> Bool { true }
    var isSecure: Bool { false }
    var settlesLate: Bool { false }
}

struct UnusedCorrector: Corrector {
    func correct(_ text: String, system: String) async throws -> ModelReply { throw CancellationError() }
}

@MainActor
@Suite(.serialized)
struct ReviewControllerTests {
    let surface = FakeSurface("😀 I has a apple and he go home.")
    let fixes = [("has", "have"), ("a apple", "an apple"), ("go", "goes")]
    let settings: AppSettings
    let messages: MessagePresenter
    let checks: ChecksController
    let review: ReviewController

    init() {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "GrammarTests")!
        defaults.removePersistentDomain(forName: "GrammarTests")
        settings = AppSettings(defaults: defaults)
        let messages = MessagePresenter(settings: settings)
        self.messages = messages
        checks = ChecksController(settings: settings, models: ModelController(settings: settings), messages: messages,
                                  targetBundle: { nil })
        review = ReviewController(settings: settings, messages: messages, checks: checks, updateBadge: { nil })
        review.secureInputIsOn = { false }
    }

    private var edits: [Edit] {
        fixes.map { Edit(range: (surface.value as NSString).range(of: $0.0), original: $0.0, replacement: $0.1) }
    }

    @discardableResult
    private func open(live: Bool = false, auto: Bool = false, island: Bool = false) -> Int? {
        let text = surface.value
        let snap = FieldSnapshot(surface: surface, pid: getpid(), text: text, selection: nil, frame: surface.frame())
        return review.open(ReviewSession(snapshot: snap, scopeLocation: 0, island: island, fieldText: text, basis: text,
                                         list: FixList(text: text, edits: edits), modelName: "Test", cloudProvider: nil,
                                         liveEligible: live,
                                         pipeline: CheckPipeline(client: UnusedCorrector()), auto: auto), live: live)
    }

    @Test func opensWithUnderlines() {
        open()
        #expect(review.session?.mode == .underlines)
        #expect(review.overlay.marks.count == 3)
        review.cancel()
        #expect(review.session == nil)
    }

    @Test func applyOneKeepsTheOthers() {
        open()
        review.applyCurrent()
        #expect(surface.value == "😀 I have a apple and he go home.")
        #expect(review.session?.list.pendingCount == 2)
        review.applyCurrent()
        review.applyCurrent()
        #expect(surface.value == "😀 I have an apple and he goes home.")
        #expect(review.session == nil, "the review ends after its last fix")
    }

    @Test func applyAllWritesEveryFix() {
        open()
        review.applyAll()
        #expect(surface.value == "😀 I have an apple and he goes home.")
        #expect(review.session == nil)
        #expect(!messages.isVisible, "no completion toast")
        #expect(surface.caret.location == (surface.value as NSString).length)
    }

    @Test func ignoredFixStaysIgnored() {
        open()
        let text = surface.value, ignored = edits[0]
        review.ignoreCurrent()
        #expect(review.session?.list.pendingCount == 2)
        #expect(!checks.userFilter(edits, in: text).contains(ignored))
        review.applyAll()
        #expect(surface.value == "😀 I has an apple and he goes home.")
    }

    @Test func typingMovesTheFixesOfALiveReview() {
        surface.value = "Hello.\n" + surface.value
        open(live: true)
        #expect(review.session?.live == true)
        surface.value = surface.value.replacingOccurrences(of: "Hello.", with: "Hello there.")
        #expect(review.syncLive())
        #expect(review.session?.list.pendingCount == 3)
        review.applyAll()
        #expect(surface.value == "Hello there.\n😀 I have an apple and he goes home.")
    }

    @Test func secureInputEndsALiveReview() {
        open(live: true)
        review.secureInputIsOn = { true }
        surface.value += " More"
        #expect(review.syncLive())
        #expect(review.session == nil)
    }

    @Test func typingEndsAReviewThatIsNotLive() {
        open()
        surface.value += " More"
        review.checkFieldUnchanged()
        #expect(review.session == nil)
    }

    @Test func refusedWriteEndsTheReviewAndChangesNothing() {
        open()
        surface.readOnly = true
        let before = surface.value
        review.applyCurrent()
        #expect(surface.value == before)
        #expect(review.session == nil)
        #expect(!review.applying)
    }

    @Test func theCardMovesOnToTheNextFix() {
        settings.popupStyle = .card
        open()
        review.openCard(on: 0, word: surface.bounds(edits[0].range, text: surface.value)!)
        review.applyCurrent()
        #expect(review.popup.isVisible)
        #expect(review.session?.list.current == 1)
        review.cancel()
    }

    @Test func afterOnePasteLaterWritesPasteStraightAway() {
        surface.takesOnlyPastes = true
        open()
        review.openCard(on: 0, word: surface.bounds(edits[0].range, text: surface.value)!)
        review.applyCurrent()
        #expect(review.session?.usedPaste == true)
        review.applyAll()
        #expect(surface.value == "😀 I have an apple and he goes home.")
        #expect(surface.writes.first == false)
        #expect(surface.writes.count > 1 && surface.writes.dropFirst().allSatisfy { $0 })
    }

    @Test func applyAllStopsAtARefusedWriteAndSaysSo() {
        // Two paragraphs, so the fixes can't go in as one write.
        surface.value = "I has a apple.\nThen he go home."
        surface.writesAccepted = 1
        open()
        review.applyAll()
        #expect(surface.value == "I has a apple.\nThen he goes home.", "the last fix goes in first")
        #expect(review.session == nil)
        #expect(messages.isVisible)
        messages.clear()
    }

    @Test func applyAllFollowsADocumentThatChangesUnderIt() {
        surface.value = "I has a apple.\nThen he go home."
        surface.followsScroll = true
        surface.onWritten = { s in
            s.value += "\nMore."
            s.onWritten = nil
        }
        open(live: true)
        review.applyAll()
        #expect(surface.value == "I have an apple.\nThen he goes home.\nMore.")
        review.cancel()
    }

    @Test func typingKeepsTheUnderlinesBeforeTheEdit() throws {
        surface.value += "\nMore text here."
        open(live: true)
        let marks = review.overlay.marks
        #expect(marks.count == 3)
        surface.value += "s"
        #expect(review.syncLive())
        #expect(review.overlay.marks == marks)
        review.cancel()
    }

    @Test func aLineBreakDropsTheUnderlinesAfterIt() {
        surface.value = "I has a apple.\nMore text here.\nThen he go home."
        open(live: true)
        surface.value = surface.value.replacingOccurrences(of: "More text", with: "More\ntext")
        #expect(review.syncLive())
        #expect(review.overlay.marks.map(\.fix) == [0, 1])
        #expect(review.session?.list.pendingCount == 3)
        review.cancel()
    }

    @Test func escMutesTheField() {
        var muted: TextSurface?
        review.onDismissed = { muted = $0 }
        open()
        review.handleKey(53)
        #expect(review.session == nil)
        #expect(muted === surface)
    }

    @Test func lateFindingsOfAnOldReviewAreDropped() throws {
        let old = try #require(open())
        review.cancel()
        let new = try #require(open())
        #expect(old != new)
        var ran = false
        review.merge(into: old, why: "test") { _ in ran = true }
        #expect(!ran)
        review.merge(into: new, why: "test") { $0.list.skip(at: 0); ran = true }
        #expect(ran)
        #expect(review.session?.list.pendingCount == 2)
        review.cancel()
    }

    @Test func automaticReviewStaysUpWhenNothingIsPending() {
        open(live: true, auto: true)
        review.applyAll()
        #expect(review.session != nil)
        #expect(review.session?.list.pendingCount == 0)
        review.cancel()
    }

    @Test(arguments: [PopupStyle.card, .bubble])
    func popupOpensOnAnUnderlineAndStepsThroughTheFixes(style: PopupStyle) {
        settings.popupStyle = style
        open()
        #expect(!review.popup.isVisible, "underlines only until a click")
        review.openCard(on: 1, word: surface.bounds(edits[1].range, text: surface.value)!)
        #expect(review.popup.isVisible)
        #expect(review.session?.list.current == 1)
        review.moveCurrent(forward: true)
        #expect(review.session?.list.current == 2)
        review.closeCard()
        #expect(!review.popup.isVisible)
        #expect(review.session != nil, "Esc on the card keeps the underlines")
        review.cancel()
    }

    @Test func cardOpensBelowAFieldWithoutTextPositions() {
        surface.noBounds = true
        open()
        #expect(review.session?.mode == .fallback)
        #expect(review.popup.isVisible)
        review.closeCard()
        #expect(review.session == nil, "there are no underlines to go back to")
        #expect(!review.popup.isVisible)
    }

    // MARK: The automatic card (no text positions)

    private func openQuietCard() throws -> Int {
        surface.noBounds = true
        return try #require(open(live: true, auto: true))
    }

    @Test func theAutomaticCardLeavesTheKeyboardAlone() throws {
        _ = try openQuietCard()
        #expect(review.session?.isQuietCard == true && review.session?.live == true)
        #expect(review.popup.isVisible && !review.popup.isKey)
        review.moveCurrent(forward: true)
        #expect(!review.popup.isKey)
        review.applyAll()
        #expect(surface.value == "😀 I have an apple and he goes home.")
        #expect(!review.popup.isVisible && review.session != nil, "it waits for the next check")
        review.cancel()
    }

    @Test func theAutomaticCardStaysPutWhileTyping() throws {
        surface.value += "\nMore text"
        _ = try openQuietCard()
        for c in " here" {
            surface.value.append(c)
            #expect(review.syncLive())
            #expect(review.popup.isVisible)
        }
        #expect(review.session?.list.pendingCount == 3)
        review.cancel()
    }

    @Test func aClosedAutomaticCardComesBackOnlyForANewFix() throws {
        let id = try openQuietCard()
        review.closeCard()
        #expect(!review.popup.isVisible && review.session?.id == id)
        surface.value += " More"
        #expect(review.syncLive())
        #expect(!review.popup.isVisible)
        // Also not when the review is opened again on the same fixes.
        review.cancel()
        let next = try #require(open(live: true, auto: true))
        #expect(!review.popup.isVisible)
        let text = surface.value, r = (text as NSString).range(of: "home")
        review.merge(into: next, why: "test") {
            $0.list.mergeReview([ReviewFix(edit: Edit(range: r, original: "home", replacement: "back home"), category: .clarity, reason: "")],
                                source: .checks, checked: text, covered: [])
        }
        #expect(review.popup.isVisible && !review.popup.isKey)
        #expect(review.session?.list.currentFix?.edit.original == "home")
        review.cancel()
    }

    @Test func escOnTheAutomaticCardMutesTheField() throws {
        var muted: TextSurface?
        review.onDismissed = { muted = $0 }
        _ = try openQuietCard()
        review.handleKey(53)
        #expect(muted === surface && review.session == nil)
    }

    // MARK: Apply all and what it leaves

    @Test func applyAllLeavesTheFixesThatNeedAYes() throws {
        settings.popupStyle = .card
        let id = try #require(open())
        let text = surface.value, r = (text as NSString).range(of: "home")
        review.merge(into: id, why: "test") {
            $0.list.mergeReview([ReviewFix(edit: Edit(range: r, original: "home", replacement: "back"), category: .rewrite, reason: "", canAutoApply: false)],
                                source: .checks, checked: text, covered: [])
        }
        #expect(review.session?.list.pendingCount == 4 && review.session?.list.applyAllCount == 3)
        review.applyAll()
        #expect(surface.value == "😀 I have an apple and he goes home.")
        #expect(review.session?.list.currentFix?.edit.replacement == "back")
        review.applyAll()
        #expect(surface.value == "😀 I have an apple and he goes back.", "⏎ applies the one shown")
        #expect(review.session == nil)
    }

    @Test func aiMarksMoveWithEveryAppliedFix() throws {
        surface.value = "I has a apple. This sentence reads robotic. Then he go home."
        let id = try #require(open(live: true))
        let ns = surface.value as NSString
        let marked = "This sentence reads robotic.", last = "Then he go home."
        review.merge(into: id, why: "test") {
            $0.aiRate = AIRateNote(score: 70, sentences: [marked, last], highlights: [marked, last].map {
                .init(range: ns.range(of: $0), sentence: $0, level: .high, score: 70)
            })
        }
        review.applyCurrent()
        func shown() -> [String] {
            review.session?.aiRate?.highlights.map { (surface.value as NSString).substring(with: $0.range) } ?? []
        }
        #expect(surface.value.hasPrefix("I have a apple.") && shown() == [marked, last])
        review.applyAll()
        #expect(surface.value == "I have an apple. This sentence reads robotic. Then he goes home.")
        #expect(review.session == nil || shown() == [marked], "a sentence that changed loses its mark")
        review.cancel()
    }

    // MARK: Late findings

    /// A review that is still to be joined by `cloud`.
    private func follow(_ id: Int, asked: Bool = true, unfinished: (() -> Void)? = nil) -> AsyncStream<ChecksController.Found?>.Continuation {
        let (stream, late) = AsyncStream<ChecksController.Found?>.makeStream()
        checks.follow(.init(text: surface.value, within: nil, field: surface.value, scopeLocation: 0, surface: surface),
                      target: .forReview(review, session: id),
                      found: Task { for await f in stream { return f }; return nil }, localShown: true, asked: asked,
                      onUnfinished: unfinished)
        return late
    }

    private func found(_ fixes: [ReviewFix], failed: Int = 0) -> ChecksController.Found {
        (fixes, CheckRunner.Result(findings: [], insights: [], covered: [], errors: [:], sent: 1, failed: failed))
    }

    private func settle(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func lateFindingsJoinWithoutMovingTheUser() async throws {
        settings.popupStyle = .card
        let id = try #require(open())
        review.openCard(on: 1, word: surface.bounds(edits[1].range, text: surface.value)!)
        var told = 0
        let late = follow(id) { told += 1 }
        #expect(checks.isFollowing)
        let r = (surface.value as NSString).range(of: "I")
        var fix = ReviewFix(edit: Edit(range: r, original: "I", replacement: "We"), category: .clarity, reason: "")
        fix.isRemote = true
        late.yield(found([fix], failed: 1))
        await settle { !checks.isFollowing }
        #expect(review.session?.list.pendingCount == 4)
        #expect(review.session?.list.currentFix?.edit == edits[1] && review.popup.isVisible)
        #expect(told == 1, "part of the answer is missing")
        review.cancel()
    }

    @Test func aReviewWaitsForFindingsStillToCome() async throws {
        let id = try #require(open())
        let late = follow(id)
        review.applyAll()
        #expect(review.session?.id == id && !review.popup.isVisible, "nothing left to do, but DeepSeek is still at it")
        late.yield(found([]))
        await settle { review.session == nil }
        #expect(review.session == nil)
    }

    @Test func anAnswerHasADeadline() async {
        let slow = Task<Int, Error> { try await Task.sleep(for: .seconds(30)); return 1 }
        guard case .late = await ChecksController.answer(of: slow, by: .now + .milliseconds(20)) else { Issue.record("not late"); return }
        guard case .answered(2) = await ChecksController.answer(of: Task { 2 }, by: .now + .seconds(5)) else { Issue.record("no answer"); return }
        let broken = Task<Int, Error> { throw URLError(.notConnectedToInternet) }
        guard case .failed = await ChecksController.answer(of: broken, by: .now + .seconds(5)) else { Issue.record("not failed"); return }
    }

    @Test func theSameDeepSeekFailureIsToldOnce() {
        var n = CloudFailureNotice()
        func auto(_ id: String = "key") -> Bool { n.shouldShow(identity: id, balance: nil, asked: false) }
        #expect(auto())
        #expect(!auto())
        let asked = n.shouldShow(identity: "key", balance: nil, asked: true)
        #expect(asked, "⌃⌥G always says it")
        #expect(!auto())
        #expect(auto("another key"))
        n.requestSucceeded()
        #expect(auto("another key"))
    }

    @Test func mergeInFallbackModeKeepsSessionAliveWhenCurrentFixChanges() throws {
        surface.noBounds = true
        let id = try #require(open())
        #expect(review.session?.mode == .fallback)
        #expect(review.popup.isVisible)
        review.merge(into: id, why: "late check") { $0.list.skip(at: 0) }
        #expect(review.session?.id == id)
        #expect(review.popup.isVisible)
        #expect(review.session?.list.current == 1)
        review.cancel()
    }

    @Test func openReplacesPreviousSessionCleanly() throws {
        let first = try #require(open())
        let second = try #require(open())
        #expect(second != first)
        #expect(review.session?.id == second)
        review.cancel()
    }

    @Test func muteRuleAndAddDictionarySkipAllMatchingPendingFixes() {
        let text = "The fooo bar and another fooo bar."
        let ns = text as NSString
        let r1 = ns.range(of: "fooo")
        let r2 = ns.range(of: "fooo", options: .backwards)
        let f1 = ReviewFix(edit: Edit(range: r1, original: "fooo", replacement: "foo"), category: .spelling, reason: "Spelling", ruleID: "test:rule")
        let f2 = ReviewFix(edit: Edit(range: r2, original: "fooo", replacement: "foo"), category: .spelling, reason: "Spelling", ruleID: "test:rule")
        surface.value = text
        var list = FixList(text: text, edits: [])
        list.mergeReview([f1, f2], source: .checks, checked: text, covered: [NSRange(location: 0, length: ns.length)])
        let snap = FieldSnapshot(surface: surface, pid: getpid(), text: text, selection: nil, frame: surface.frame())
        let s = ReviewSession(snapshot: snap, scopeLocation: 0, island: false, fieldText: text, basis: text,
                              list: list, modelName: "Test", cloudProvider: nil,
                              liveEligible: false, pipeline: CheckPipeline(client: UnusedCorrector()), auto: false)
        _ = review.open(s, live: false)
        review.muteCurrentRule()
        #expect(review.session == nil)
    }

    @Test func islandShowsTheReviewAndEndsWithIt() {
        settings.popupStyle = .island
        open(island: true)
        #expect(review.island.isVisible)
        #expect(!review.popup.isVisible)
        review.applyCurrent()
        #expect(review.session?.list.pendingCount == 2)
        review.endReview()
        #expect(review.session == nil)
        review.island.hide(animated: false)
    }

    @Test func applyingAllClosesIslandWithoutADonePrompt() async throws {
        settings.popupStyle = .island
        open(island: true)
        review.applyAll()
        #expect(review.session == nil)
        // `hide()` fades out over 0.2 s. A done prompt would stay on screen for 2.8 s.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!review.island.isVisible)
        #expect(!messages.isVisible)
    }
}

@MainActor
struct AppSettingsTests {
    @Test func choicesSurviveARelaunch() {
        let defaults = UserDefaults(suiteName: "GrammarSettingsTests")!
        defaults.removePersistentDomain(forName: "GrammarSettingsTests")
        defer { defaults.removePersistentDomain(forName: "GrammarSettingsTests") }
        let s = AppSettings(defaults: defaults)
        #expect(!s.improve)
        #expect(s.checkOptions(for: nil).level == .full && !s.checkOptions(for: nil).wording)
        s.improve = true
        #expect(s.checkOptions(for: nil).level == .full && s.checkOptions(for: nil).wording)
        s.popupStyle = .bubble
        s.checkLevel = .grammar
        s.englishVariant = .uk
        s.snippetsText = "brb = be right back"
        #expect(s.englishLevel == nil && s.checkContext.level == nil)
        s.englishLevel = .b2
        s.underlineAsYouType = false
        s.onlineChecksEnabled = false
        s.setAppMode(.manual, bundleID: "com.example.editor")
        s.setPaused(true, bundleID: "com.example.notes")
        let again = AppSettings(defaults: defaults)
        #expect(again.popupStyle == .bubble)
        #expect(again.improve)
        #expect(again.checkLevel == .grammar)
        #expect(again.checkOptions(for: nil).level == .grammar)
        #expect(again.englishVariant == .uk)
        #expect(again.snippetsText == "brb = be right back")
        #expect(again.englishLevel == .b2 && again.checkContext.advancedContext.level == .b2)
        #expect(!again.underlineAsYouType)
        #expect(!again.onlineChecksEnabled && !again.dualMode)
        #expect(again.appMode("com.example.editor") == .manual)
        #expect(again.isPaused("com.example.notes"))
    }

    @Test func appModesDecideWhatRunsWhileTyping() {
        let defaults = UserDefaults(suiteName: "GrammarModesTests")!
        defaults.removePersistentDomain(forName: "GrammarModesTests")
        defer { defaults.removePersistentDomain(forName: "GrammarModesTests") }
        let s = AppSettings(defaults: defaults)
        let id = "com.example.notes"
        #expect(s.autoCheckAllowed(id))
        s.setAppMode(.manual, bundleID: id)
        #expect(!s.autoCheckAllowed(id))
        s.setPaused(true, bundleID: id)
        #expect(!s.autoCheckAllowed(id))
        s.setPaused(false, bundleID: id)
        #expect(s.autoCheckAllowed(id))
        s.underlineAsYouType = false
        #expect(!s.autoCheckAllowed(id))
    }

    @Test func legacyCloudChoiceSurvivesTheDualModeMigration() {
        let defaults = UserDefaults(suiteName: "GrammarLegacyModelTests")!
        defaults.removePersistentDomain(forName: "GrammarLegacyModelTests")
        defer { defaults.removePersistentDomain(forName: "GrammarLegacyModelTests") }
        defaults.set("cloud", forKey: "modelSource")
        #expect(AppSettings(defaults: defaults).prefersCloudBase)

        defaults.set("apple", forKey: "modelSource")
        #expect(!AppSettings(defaults: defaults).prefersCloudBase)
    }

    @Test func appsPausedInAnOldVersionBecomeOffOnce() {
        let suite = "GrammarPausedAppsMigrationTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.example.notes"], forKey: "pausedApps")
        defaults.set(["com.example.editor": "manual"], forKey: "appModes")
        let s = AppSettings(defaults: defaults)
        #expect(s.appMode("com.example.notes") == .off)
        #expect(s.appMode("com.example.editor") == .manual)
        #expect(defaults.object(forKey: "pausedApps") == nil)
        #expect(defaults.dictionary(forKey: "appModes") as? [String: String]
            == ["com.example.notes": "off", "com.example.editor": "manual"])
    }

    @Test func newReportChecksJoinExistingSettingsOnlyOnce() {
        let suite = "GrammarCheckDefaultsMigrationTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["clarity"], forKey: AppSettings.Key.enabledChecks)

        let first = AppSettings(defaults: defaults)
        #expect(first.enabledChecks.contains(.clarity))
        #expect(first.enabledChecks.contains(.email))
        #expect(first.enabledChecks.contains(.writingReports))

        let relaunchedBeforeChange = AppSettings(defaults: defaults)
        #expect(relaunchedBeforeChange.enabledChecks.contains(.email))
        #expect(relaunchedBeforeChange.enabledChecks.contains(.writingReports))

        first.setCheck(.email, on: false)
        let second = AppSettings(defaults: defaults)
        #expect(!second.enabledChecks.contains(.email))
        #expect(second.enabledChecks.contains(.writingReports))
    }

    @Test func theEndOfAReviewClearsTheWholeCardContinuation() {
        let c = CardContinuation()
        c.moveOn(in: "Notes")
        c.waitToReturn(in: "Notes") { false }
        c.reset()
        #expect(!c.isMovingOn && !c.isWaitingToReturn)
    }

    @Test func aiRateNoteUsesDirectLLMScoreAndTracksLiveEdits() {
        let machine = " Moreover, it serves as a testament to human ingenuity, highlighting our ability to adapt. It is not just a tool, "
            + "but a catalyst for change. Furthermore, it fosters a vibrant landscape of innovation, underscoring its pivotal role in "
            + "every field of work today and tomorrow."
        let text = "First sentence is fine. Second sentence reads robotic. Third sentence also reads robotic." + machine
        let ns = text as NSString
        let s2 = ns.range(of: "Second sentence reads robotic.")
        let s3 = ns.range(of: "Third sentence also reads robotic.")

        // Direct LLM score >= 65 -> high-risk highlights with exact ranges.
        let high = ChecksController.aiRateNote(AIRate(score: 82, sentences: [s2, s3], weight: ns.length), in: text)
        #expect(high?.score == 82)
        #expect(high?.highlights.count == 2)
        #expect(high?.highlights.allSatisfy { $0.level == .high } == true)

        // The model's word alone is never "strong", and short text gets no rate.
        let plain = "First sentence is fine. Second sentence reads robotic. " + String(repeating: "We met Sam at the station and walked home. ", count: 6)
        let alone = ChecksController.aiRateNote(AIRate(score: 95, sentences: [s2], weight: 200), in: plain)
        #expect(alone?.score == 64 && alone?.highlights.first?.level == .medium)
        #expect(ChecksController.aiRateNote(AIRate(score: 95, sentences: [s2], weight: 50), in: "First sentence is fine. Second sentence reads robotic.") == nil)

        // Without a sentence that is in the text, the model's score can't raise the rate above the local one.
        let local = AIStyleSignals.analyse(plain).score
        #expect(local < 50)
        for sentences in [[], [NSRange(location: 9_000, length: 5)]] {
            let unquoted = ChecksController.aiRateNote(AIRate(score: 95, sentences: sentences, weight: 200), in: plain)
            #expect(unquoted?.score == local && unquoted?.hasHighlights == false)
        }
        #expect(ChecksController.aiRateNote(AIRate(score: 0, sentences: [], weight: 200), in: text)?.score == 0, "it may still lower it")

        // Direct LLM score 50...64 -> medium-risk highlights.
        let med = ChecksController.aiRateNote(AIRate(score: 58, sentences: [s2], weight: ns.length), in: text)
        #expect(med?.score == 58)
        #expect(med?.highlights.first?.level == .medium)

        // Direct LLM score < 50 -> no highlights even if local text has signals.
        let low = ChecksController.aiRateNote(AIRate(score: 25, sentences: [s2], weight: ns.length), in: text)
        #expect(low?.score == 25)
        #expect(low?.hasHighlights == false)

        // Editing inside s2 drops s2 and shifts s3 accurately.
        var editable = high!
        editable.textEdited(TextChange(range: NSRange(location: s2.location + 2, length: 4), replacement: "XX"))
        #expect(editable.highlights.count == 1)
        #expect(editable.highlights[0].range == NSRange(location: s3.location - 2, length: s3.length))
    }

    @Test func focusGraceTokenDoesNotLeakOnCancel() {
        weak var weakToken: FocusGraceToken?
        weak var weakSurface: FakeSurface?
        do {
            let s = FakeSurface("hello")
            weakSurface = s
            let token = FocusGrace.wait(surface: s, pid: getpid(), done: { _, _ in })
            weakToken = token
            token.cancel()
        }
        #expect(weakToken == nil)
        #expect(weakSurface == nil)
    }

    @Test func isolatedAppSettingsDoesNotMutateGlobalAppearance() {
        let originalTone = DS.tone
        let originalOpacity = DS.popupOpacity
        let originalCurve = DS.underlineCurve
        let isolated = UserDefaults(suiteName: "GrammarTests.Isolation")!
        isolated.removePersistentDomain(forName: "GrammarTests.Isolation")
        let s = AppSettings(defaults: isolated)
        let alternateTone = ColorTone.allCases.first { $0 != originalTone } ?? originalTone
        s.colorTone = alternateTone
        s.popupOpacity = originalOpacity > 0.5 ? 0.2 : 0.9
        s.underlineCurve = originalCurve > 0.5 ? 0.1 : 0.8
        #expect(DS.tone == originalTone)
        #expect(DS.popupOpacity == originalOpacity)
        #expect(DS.underlineCurve == originalCurve)
    }
}
