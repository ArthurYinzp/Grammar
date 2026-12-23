import Foundation
import Testing
@testable import GrammarCore

@Suite struct PolicyUpgradeTests {
    @Test func conflictArbiterStopsSuggestionFromOverridingError() {
        let text = "She go to school every day."
        let ns = text as NSString
        let all = [NSRange(location: 0, length: ns.length)]
        var list = FixList(text: text, edits: [])

        // Tier 2 (.error) from `.advanced`
        let grammarError = ReviewFix(
            edit: Edit(range: ns.range(of: "She go"), original: "She go", replacement: "She goes"),
            category: .grammar,
            reason: "Agreement.",
            severity: .error,
            confidence: 0.82,
            isRemote: true
        )
        list.mergeReview([grammarError], source: .advanced, checked: text, covered: all)

        // Tier 1 (.suggestion) from `.checks` (e.g. composed remote `tone`/`aiStyle`) must NOT override it!
        let weakSuggestion = ReviewFix(
            edit: Edit(range: ns.range(of: "She go to school"), original: "She go to school", replacement: "She attends school"),
            category: .tone,
            reason: "More formal.",
            severity: .suggestion,
            confidence: 0.9,
            canAutoApply: false,
            isRemote: true,
            priority: 25
        )
        list.mergeReview([weakSuggestion], source: .checks, checked: text, covered: all)
        #expect(list.fixes.count == 1)
        #expect(list.fixes[0].edit.replacement == "She goes")
        #expect(list.fixes[0].severity == .error)

        // Tier 3 (explicit user rule) DOES override both `.error` and `.suggestion`.
        let userRule = ReviewFix(
            edit: Edit(range: ns.range(of: "She go"), original: "She go", replacement: "She travels"),
            category: .style,
            reason: "House style.",
            severity: .preference,
            confidence: 1,
            canAutoApply: false,
            isRemote: false,
            isUserRule: true,
            priority: 30
        )
        list.mergeReview([userRule], source: .checks, checked: text, covered: all)
        #expect(list.fixes.count == 1)
        #expect(list.fixes[0].edit.replacement == "She travels")
        #expect(list.fixes[0].isUserRule)
    }

    @Test func writingPolicyRespectsSpellingAndCloudGate() {
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: false, hasDeepSeek: true) == .off)
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: true, hasDeepSeek: false) == .off)
        #expect(WritingPolicy.resolveRemoteMode(onlineChecksEnabled: true, hasDeepSeek: true) == .cloud)

        let spellingKinds = WritingPolicy.enabledAdvancedKinds(level: .spelling, improve: true, clarityOn: true, academicOn: true)
        #expect(spellingKinds == [.translation])

        let lowPower = PowerPolicy.resolve(lowPowerMode: true)
        #expect(lowPower.debounceMilliseconds > PowerPolicy.resolve(lowPowerMode: false).debounceMilliseconds)
        #expect(lowPower.remoteLanes == 1)
    }

    @Test func fullKeepsPunctuationWithoutWordingSuggestions() {
        let text = "However we left"
        let comma = Edit(range: NSRange(location: 0, length: 7), original: "However", replacement: "However,")
        let stop = Edit(range: NSRange(location: 15, length: 0), original: "", replacement: ".")
        let word = "We utilise the garden when the big sun is up and go to the house at night."
        let wording = Edit(range: NSRange(location: 0, length: (word as NSString).length), original: word,
                           replacement: "They utilise the yard when the bright sun is up and return to the house at dusk.")
        #expect(FixClassifier.classify(wording, in: word) == .rewrite)
        func run(_ edits: [Edit], _ level: CheckLevel, _ wording: Bool, _ text: String) -> [Edit] {
            edits.flatMap { EditFilter.filter($0, level: level, wording: wording, in: text) }
        }
        for wants in [true, false] {
            #expect(run([comma, stop], .full, wants, text) == [comma, stop])
            #expect(EditFilter.allows(wording, level: .full, wording: wants, in: word) == wants)
        }
        #expect(!run([comma, stop], .grammar, false, text).contains(comma))
        #expect(run([comma, stop], .spelling, true, text).isEmpty)
    }

    @Test func ignoredFixesSurviveEditsNextToThem() throws {
        func edit(_ old: String, _ new: String, in text: String) -> Edit {
            Edit(range: (text as NSString).range(of: old), original: old, replacement: new)
        }
        let text = "The committee discuss about the budget on Monday morning."
        var store = SuppressionStore()
        store.ignoreInstance(edit("discuss about", "discusses", in: text), in: text)

        let typed = "The committee discuss about the annual budget on Monday morning in Cardiff."
        #expect(store.shouldSuppress(edit: edit("discuss about", "discusses", in: typed), in: typed))
        let other = "My friends discuss about football every single evening."
        #expect(!store.shouldSuppress(edit: edit("discuss about", "discusses", in: other), in: other), "another sentence")
        #expect(!store.shouldSuppress(edit: edit("discuss about", "discussed", in: text), in: text), "another fix")

        // Ignored one by one, offered as one edit, and the other way round.
        let two = "Yesterday teh teacher recieve seven letters from parents."
        let apart = [edit("teh", "the", in: two), edit("recieve", "received", in: two)]
        let merged = edit("teh teacher recieve", "the teacher received", in: two)
        var a = SuppressionStore(), b = SuppressionStore()
        a.ignoreInstance(apart[0], in: two)
        #expect(!a.shouldSuppress(edit: merged, in: two), "half of it wasn't ignored")
        a.ignoreInstance(apart[1], in: two)
        #expect(a.shouldSuppress(edit: merged, in: two))
        b.ignoreInstance(merged, in: two)
        #expect(apart.allSatisfy { b.shouldSuppress(edit: $0, in: two) })

        let json = String(decoding: try JSONEncoder().encode(b), as: UTF8.self).lowercased()
        for word in ["teh", "teacher", "parents", "received"] { #expect(!json.contains(word)) }
    }

    @Test func ignoresStoredByTheOldVersionStillCount() throws {
        let text = "We sent teh letter."
        let edit = Edit(range: (text as NSString).range(of: "teh"), original: "teh", replacement: "the")
        let hash = try #require(SuppressionStore.fingerprint(edit, in: text))
        let old = #"{"instanceCapacity":1000,"ignoredOrder":["\#(hash)"],"mutedRules":["a/b"],"mutedCategoriesByApp":{}}"#
        let store = try JSONDecoder().decode(SuppressionStore.self, from: Data(old.utf8))
        #expect(store.ignoredCount == 1 && store.isRuleMuted("a/b"))
        #expect(store.shouldSuppress(edit: edit, in: text))
    }

    @Test func personalPhrasesProtectEveryWordOfThem() {
        let text = "We met Zhong  Peng\nYin at the open day, and Peng left."
        let ns = text as NSString
        let mine = PersonalPhrases(["zhong peng yin", "Open Day"])
        #expect(mine.ranges(in: text).map(ns.substring(with:)) == ["Zhong  Peng\nYin", "open day"])
        let inside = ns.range(of: "Peng"), outside = ns.range(of: "Peng", options: .backwards)
        #expect(mine.changed(by: Edit(range: inside, original: "Peng", replacement: "Penguin"), in: text))
        #expect(!mine.changed(by: Edit(range: outside, original: "Peng", replacement: "Penguin"), in: text))
    }

    @Test func editGuardEnforcesOxfordCasualAndUKCollectiveRulesOnLLMSuggestions() {
        // Oxford comma off drops an added serial comma (LLM quotes the word plus comma).
        let listText = "I bought apples, bananas and pears."
        let commaInsert = Edit(range: (listText as NSString).range(of: "bananas"),
                               original: "bananas", replacement: "bananas,")
        #expect(EditGuard.validateSuggestion(commaInsert, category: .punctuation, in: listText,
                                             options: CheckOptions(oxfordComma: false)) == nil)
        #expect(EditGuard.validateSuggestion(commaInsert, category: .punctuation, in: listText,
                                             options: CheckOptions(oxfordComma: true)) != nil)

        // UK collective noun singularization dropped in UK mode.
        let ukText = "The team are ready."
        let nsUK = ukText as NSString
        let verbFix = Edit(range: nsUK.range(of: "are"), original: "are", replacement: "is")
        #expect(EditGuard.validateSuggestion(verbFix, category: .grammar, in: ukText,
                                             options: CheckOptions(variant: .uk)) == nil)

        // Chat slang expansion dropped.
        let slangText = "plz send it"
        let nsSlang = slangText as NSString
        let slangFix = Edit(range: nsSlang.range(of: "plz"), original: "plz", replacement: "please")
        #expect(EditGuard.validateSuggestion(slangFix, category: .style, in: slangText,
                                             options: CheckOptions(level: .full)) == nil)
    }

    @Test func suppressionStorePersistsWithoutPlaintextAndSupportsRulesAndApps() throws {
        var store = SuppressionStore()
        let text = "We discussed the confidential roadmap and the teh issue near the end of the message with the whole team."
        let ns = text as NSString
        let edit = Edit(range: ns.range(of: "teh"), original: "teh", replacement: "the")
        store.ignoreInstance(edit, in: text)
        store.muteRule("email-tone/hope-email-finds-well")
        store.muteCategory(.clarity, in: "com.tinyspeck.slackmacgap")

        // Round-trip encode: must not contain raw user words.
        let data = try JSONEncoder().encode(store)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("confidential"))
        #expect(!json.contains("roadmap"))

        let decoded = try JSONDecoder().decode(SuppressionStore.self, from: data)
        #expect(decoded.shouldSuppress(edit: edit, in: text))
        // Editing far away in the same sentence must NOT resurrect the ignored instance!
        let editedText = "We briefly reviewed the confidential roadmap and the teh issue near the end of the message with the whole team."
        let editedNS = editedText as NSString
        let editedEdit = Edit(range: editedNS.range(of: "teh"), original: "teh", replacement: "the")
        #expect(decoded.shouldSuppress(edit: editedEdit, in: editedText))
        #expect(decoded.isRuleMuted("email-tone/hope-email-finds-well"))
        #expect(decoded.isCategoryMuted(.clarity, in: "com.tinyspeck.slackmacgap"))
        #expect(!decoded.isCategoryMuted(.clarity, in: "com.apple.mail"))
    }

    @Test func codeAppLearnerDecaysForHybridApps() {
        var learner = CodeAppLearner()
        let code = CodeDetector.Verdict(codeChars: 200, totalChars: 220, codeLines: 6, lines: 6, strongLines: 4)
        let prose = CodeDetector.Verdict(codeChars: 0, totalChars: 150, codeLines: 0, lines: 3, strongLines: 0)
        learner.note("com.example.hybrid", verdict: code)
        learner.note("com.example.hybrid", verdict: code)
        learner.note("com.example.hybrid", verdict: prose)
        #expect(learner.codeFields["com.example.hybrid"] == 1)
        #expect(!learner.isLearned("com.example.hybrid"))
    }

    @Test func updateRulesSupportLowPowerBackoffAndSkippedVersion() {
        #expect(!UpdateTiming.canInstallNow(busy: false, secondsSinceInput: 300, lowPowerMode: true))
        #expect(UpdateTiming.canInstallNow(busy: false, secondsSinceInput: 300, lowPowerMode: false))
        #expect(UpdateTiming.failureBackoffSeconds(failures: 1) == 3_600)
        #expect(UpdateTiming.failureBackoffSeconds(failures: 2) == 7_200)
        #expect(UpdateTiming.failureBackoffSeconds(failures: 10) == 86_400)

        let now = Date()
        #expect(UpdateNudge.badge(version: "1.0.15", current: "1.0.14", found: now, now: now,
                                  skippedVersion: "1.0.15") == nil)
        #expect(UpdateNudge.badge(version: "1.0.16", current: "1.0.14", found: now, now: now,
                                  skippedVersion: "1.0.15") != nil)
    }

    @Test func writingDomainDetectsEmailAndChat() {
        #expect(WritingDomain.detect(bundleID: "com.apple.mail") == .email)
        #expect(WritingDomain.detect(bundleID: "com.tinyspeck.slackmacgap") == .chat)
        #expect(WritingDomain.detect(bundleID: "com.apple.Notes",
                                     text: "Hi Alex,\n\nThanks for the update.\n\nBest,\nSam") == .email)
        #expect(WritingDomain.detect(bundleID: "com.apple.Notes",
                                     text: "Just a quick reminder for tomorrow.") == .general)
    }

    @Test func writingDomainDetectsAcademicAndPolicyAdapts() {
        let paper = "Abstract\n\nRecent empirical studies (Smith, 2024) confirm the hypothesis with p < 0.05."
        #expect(WritingDomain.detect(bundleID: "com.apple.Notes", text: paper) == .academic)
        #expect(WritingDomain.detect(bundleID: "com.apple.Notes",
                                     text: "Previous work by Chen et al. showed strong gains across benchmarks.") == .academic)

        let chatPolicy = WritingPolicy.resolve(
            bundleID: "com.tinyspeck.slackmacgap",
            storedAppModes: [:], learnedCodeApps: [],
            variant: .us, storedCheckLevel: .full, improve: true, casualMode: true,
            protectTokens: true, oxfordComma: true, clarityOn: true, academicOn: true,
            onlineChecksEnabled: true, hasDeepSeek: true
        )
        #expect(chatPolicy.domain == .chat)
        #expect(!chatPolicy.allowAcademic)
        #expect(!chatPolicy.includeAIRate)
        #expect(chatPolicy.allowClarity)

        let academicPolicy = WritingPolicy.resolve(
            bundleID: "com.apple.Notes", text: paper,
            storedAppModes: [:], learnedCodeApps: [],
            variant: .uk, storedCheckLevel: .full, improve: true, casualMode: true,
            protectTokens: true, oxfordComma: true, clarityOn: true, academicOn: true,
            onlineChecksEnabled: true, hasDeepSeek: true
        )
        #expect(academicPolicy.domain == .academic)
        #expect(academicPolicy.allowAcademic)
        #expect(academicPolicy.includeAIRate)

        let ctx = AdvancedPromptContext(variant: .uk, domain: .academic)
        #expect(ctx.promptBlock.contains("Writing domain: academic"))
        #expect(!AdvancedPromptContext(variant: .uk, domain: .general).promptBlock.contains("Writing domain:"))
    }

    @Test func spellingOnlyModeSkipsPureEnglishParagraphsInAdvancedChecker() async throws {
        final class CountingReviewer: JSONCompleting, @unchecked Sendable {
            let lock = NSLock()
            var calls: [String] = []
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                lock.withLock { calls.append(user) }
                return ModelReply(
                    text: #"{"fixes":[{"original":"实验","replacement":"experiment","type":"translation","reason":"English."}]}"#,
                    truncated: false
                )
            }
        }
        let client = CountingReviewer()
        let checker = AdvancedChecker(client: client, enabledKinds: [.translation], includeAIRate: false)

        let pureEnglish = "The results are fine and everything looks completely ready for launch."
        let r1 = try await checker.check(pureEnglish)
        #expect(r1.sent == 0 && client.calls.isEmpty && r1.fixes.isEmpty)

        let mixed = "We ran the 实验 twice before the deadline."
        let r2 = try await checker.check(mixed)
        #expect(r2.sent == 1 && client.calls.count == 1 && r2.fixes.count == 1)
        #expect(r2.fixes[0].kind == .translation)
    }

    @Test func suggestionValidatorTrimsUnchangedOuterProtectedTokens() {
        let text = "Visit https://example.com and recieve updates."
        let ns = text as NSString
        let protected = ProtectedTokens.ranges(in: text)
        let quoted = "Visit https://example.com and recieve"
        let edit = Edit(range: ns.range(of: quoted), original: quoted, replacement: "Visit https://example.com and receive")
        let result = SuggestionValidator.validate(edit, category: .spelling, in: text, protected: protected)
        #expect(result.isValid)
        #expect(result.edit?.original == "recieve")
        #expect(result.edit?.replacement == "receive")

        // Actually changing the URL must still be rejected.
        let bad = Edit(range: ns.range(of: quoted), original: quoted, replacement: "Visit https://other.com and receive")
        #expect(SuggestionValidator.validate(bad, category: .spelling, in: text, protected: protected).issue == .protectedToken)
    }

    @Test func editGuardEnforcesConfidenceFloorForSuggestionsOnly() {
        let text = "The report is very good today."
        let ns = text as NSString
        let edit = Edit(range: ns.range(of: "very good"), original: "very good", replacement: "strong")
        #expect(EditGuard.validateSuggestion(edit, category: .clarity, in: text, options: CheckOptions(),
                                             severity: .suggestion, confidence: 0.30) == nil)
        #expect(EditGuard.validateSuggestion(edit, category: .clarity, in: text, options: CheckOptions(),
                                             severity: .suggestion, confidence: 0.72) != nil)
        // Errors are never dropped by the subjective confidence floor.
        let errText = "She go to school."
        let errEdit = Edit(range: (errText as NSString).range(of: "go"), original: "go", replacement: "goes")
        #expect(EditGuard.validateSuggestion(errEdit, category: .grammar, in: errText, options: CheckOptions(),
                                             severity: .error, confidence: 0.30) != nil)
    }

    @Test func grammarRulesBackstopCatchesAdverbsModalOfAndDoubledFunctionWords() {
        #expect(GrammarRules.apply(to: "I didn't even saw it.") == "I didn't even see it.")
        #expect(GrammarRules.apply(to: "She will never went back.") == "She will never go back.")
        #expect(GrammarRules.apply(to: "We should of tested this.") == "We should have tested this.")
        #expect(GrammarRules.apply(to: "We should of course test this.") == "We should of course test this.")
        #expect(GrammarRules.apply(to: "Fix the the bug in the code.") == "Fix the bug in the code.")
        // Correct sentences stay as written.
        #expect(GrammarRules.apply(to: "What are you looking for for dinner?") == "What are you looking for for dinner?")
        #expect(GrammarRules.apply(to: "I take vitamin A a day after lunch.") == "I take vitamin A a day after lunch.")
        #expect(GrammarRules.apply(to: "The might of read armies.") == "The might of read armies.")
        #expect(GrammarRules.apply(to: "How do paid users cancel?") == "How do paid users cancel?")
        #expect(GrammarRules.apply(to: "Where does lost data go?") == "Where does lost data go?")
        #expect(GrammarRules.apply(to: "What do left-handed people use?") == "What do left-handed people use?")
        #expect(GrammarRules.apply(to: "She will found a company.") == "She will found a company.")
        #expect(GrammarRules.apply(to: "They will fell the tree.") == "They will fell the tree.")
        #expect(GrammarRules.apply(to: "Then Will went home.") == "Then Will went home.")
        #expect(GrammarRules.apply(to: "In May came the rain.") == "In May came the rain.")
        #expect(GrammarRules.apply(to: "The trash can fell over.") == "The trash can fell over.")
        #expect(GrammarRules.apply(to: "His last will left nothing.") == "His last will left nothing.")
        #expect(GrammarRules.apply(to: "He did went home.") == "He did go home.")
        #expect(GrammarRules.apply(to: "I will found it.") == "I will find it.")
        #expect(GrammarRules.apply(to: "This is a a test.") == "This is a test.")
        #expect(GrammarRules.apply(to: "He had had enough and I know that that is true.")
            == "He had had enough and I know that that is true.")
    }

    @Test func checkSchedulerAdaptiveDelayTracksSentenceBoundaryAndMidWord() {
        let base: Duration = .milliseconds(450)
        // Mid-word typing slows down slightly to avoid speculative requests.
        let midWord = CheckScheduler.adaptiveDelay(
            base: base, text: "Hello wor", scope: .init(cursor: 9, typing: true))
        #expect(midWord == .milliseconds(650))
        // Right after a completed sentence speeds up.
        let sentenceEnd = CheckScheduler.adaptiveDelay(
            base: base, text: "Hello world. ", scope: .init(cursor: 13, typing: true))
        #expect(sentenceEnd == .milliseconds(270))
        // Non-typing scope keeps base delay unchanged.
        let nonTyping = CheckScheduler.adaptiveDelay(
            base: base, text: "Hello wor", scope: .init(cursor: 9, typing: false))
        #expect(nonTyping == base)
        // Freshly committed Chinese characters are NOT mid-word English and speed up trigger debounce.
        let zhText = "今天开会讨论项目进度"
        let zhNS = zhText as NSString
        #expect(SentenceSplitter.wordBeingTyped(in: zhNS, caret: zhNS.length) == nil)
        let zhDelay = CheckScheduler.adaptiveDelay(
            base: base, text: zhText, scope: .init(cursor: zhNS.length, typing: true))
        #expect(zhDelay == .milliseconds(270))
    }

    @Test func checkPipelineSkipsShortPureChineseWithoutWastingEnglishRequests() async throws {
        let model = FakeCorrector([("We was running the 实验 yesterday.", "We were running the 实验 yesterday.")])
        let pipe = CheckPipeline(client: model)

        // Short Chinese with punctuation or a short English word (< 20 chars) must skip the base English model with 0 requests.
        let shortZh = try await pipe.check("今天 meeting 很顺利")
        #expect(shortZh.requests == 0)
        #expect(shortZh.foreignChunks == 1)

        // Pure short Chinese with no spaces is also skipped with 0 requests.
        let pureZh = try await pipe.check("今天开会很顺利")
        #expect(pureZh.requests == 0)

        // Mixed English+Chinese sentence still gets English grammar checked by the base pipeline.
        let mixed = try await pipe.check("We was running the 实验 yesterday.")
        #expect(mixed.requests == 1)
        #expect(Diff.apply(mixed.edits, to: "We was running the 实验 yesterday.") == "We were running the 实验 yesterday.")
    }

    @Test func aiRateRunsDirectlyWithLargeModelAndNeverOnAppleOnlyOrSpellingOnly() {
        // With DeepSeek enabled, AI rate is included even when Improve is off (default).
        let deepSeekDefault = WritingPolicy.resolve(
            bundleID: "com.apple.Notes",
            storedAppModes: [:], learnedCodeApps: [],
            variant: .us, storedCheckLevel: .full, improve: false, casualMode: true,
            protectTokens: true, oxfordComma: false, clarityOn: true, academicOn: true,
            onlineChecksEnabled: true, hasDeepSeek: true
        )
        #expect(deepSeekDefault.remoteMode == .cloud)
        #expect(deepSeekDefault.includeAIRate)

        // Apple-only (remote == .off) never enables AI rate.
        let appleOnly = WritingPolicy.resolve(
            bundleID: "com.apple.Notes",
            storedAppModes: [:], learnedCodeApps: [],
            variant: .us, storedCheckLevel: .full, improve: true, casualMode: true,
            protectTokens: true, oxfordComma: false, clarityOn: true, academicOn: true,
            onlineChecksEnabled: false, hasDeepSeek: false
        )
        #expect(appleOnly.remoteMode == .off)
        #expect(!appleOnly.includeAIRate)

        // Spelling-only mode never enables AI rate.
        let spellingOnly = WritingPolicy.resolve(
            bundleID: "com.apple.Notes",
            storedAppModes: [:], learnedCodeApps: [],
            variant: .us, storedCheckLevel: .spelling, improve: true, casualMode: true,
            protectTokens: true, oxfordComma: false, clarityOn: true, academicOn: true,
            onlineChecksEnabled: true, hasDeepSeek: true
        )
        #expect(!spellingOnly.includeAIRate)
    }
}
