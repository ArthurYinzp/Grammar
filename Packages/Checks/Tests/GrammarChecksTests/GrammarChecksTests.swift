import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

/// A client that answers from a closure and counts requests.
final class FakeClient: JSONCompleting, @unchecked Sendable {
    let answer: @Sendable (String, String) -> String
    private let lock = NSLock()
    private var _calls: [(user: String, system: String)] = []
    var calls: [(user: String, system: String)] { lock.withLock { _calls } }

    init(_ answer: @escaping @Sendable (String, String) -> String) { self.answer = answer }

    func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
        lock.withLock { _calls.append((user, system)) }
        return ModelReply(text: answer(user, system), truncated: false)
    }
}

func sub(_ text: String, _ r: NSRange) -> String { (text as NSString).substring(with: r) }

@Suite struct KernelTests {
    struct Fixed: Check {
        var descriptor: CheckDescriptor
        var findings: [Finding]
        func run(_ input: CheckInput) async throws -> CheckOutput { CheckOutput(findings: findings) }
    }

    static func d(_ id: CheckID, trigger: CheckTrigger = .asYouType, privacy: CheckPrivacy = .staysOnMac, priority: Int = 10) -> CheckDescriptor {
        CheckDescriptor(id: id, output: .findings, scope: .paragraph, trigger: trigger, engine: .rules, privacy: privacy, priority: priority)
    }

    @Test func registryRule() {
        let local = Self.d(.inclusive)
        let cloud = Self.d(.tone, privacy: .sendsTo(provider: "deepseek"))
        let onDemand = Self.d(.rubric, trigger: .onDemand)
        let all: Set<CheckID> = [.inclusive, .tone, .rubric]
        #expect(CheckRegistry.allows(local, CheckGate(enabled: all)))
        #expect(!CheckRegistry.allows(local, CheckGate(enabled: [])))
        #expect(!CheckRegistry.allows(local, CheckGate(enabled: all, appMode: .off, onDemand: true)))
        #expect(!CheckRegistry.allows(local, CheckGate(enabled: all, appMode: .manual)))
        #expect(CheckRegistry.allows(local, CheckGate(enabled: all, appMode: .manual, onDemand: true)))
        #expect(!CheckRegistry.allows(cloud, CheckGate(enabled: all)))
        #expect(CheckRegistry.allows(cloud, CheckGate(enabled: all, allowedProviders: ["deepseek"])))
        #expect(!CheckRegistry.allows(onDemand, CheckGate(enabled: all)))
        #expect(CheckRegistry.allows(onDemand, CheckGate(enabled: all, onDemand: true)))
    }

    @Test func mergeByPriority() {
        let a = Finding(edit: Edit(range: NSRange(location: 0, length: 5), original: "aaaaa", replacement: "b"), category: .grammar, reason: "", check: .proofread)
        let b = Finding(edit: Edit(range: NSRange(location: 2, length: 5), original: "aaaaa", replacement: "c"), category: .style, reason: "", check: .styleGuide)
        let c = Finding(edit: Edit(range: NSRange(location: 10, length: 1), original: "x", replacement: "y"), category: .grammar, reason: "", check: .proofread)
        let merged = CheckRunner.merge([(0, [a, c]), (30, [b])])
        #expect(merged.map(\.check) == [.styleGuide, .proofread])
        #expect(merged.map(\.edit.range.location) == [2, 10])
    }

    @Test func mergeUsesMetadataAndKeepsLosingAlternatives() {
        let low = Finding(edit: Edit(range: NSRange(location: 0, length: 5), original: "aaaaa", replacement: "better"),
                          category: .clarity, reason: "", check: .clarity, confidence: 0.6, canAutoApply: false)
        let high = Finding(edit: Edit(range: NSRange(location: 0, length: 5), original: "aaaaa", replacement: "best"),
                           category: .clarity, reason: "", check: .clarity, confidence: 0.9, canAutoApply: false)
        let merged = CheckRunner.merge([(25, [low]), (25, [high])])
        #expect(merged.count == 1)
        #expect(merged[0].edit.replacement == "best")
        #expect(merged[0].alternatives == ["better"])
    }

    @Test func findingMetadataSurvivesReviewMerge() {
        let text = "The wording is clear enough today."
        let finding = Finding(edit: Edit(range: NSRange(location: 4, length: 7), original: "wording", replacement: "text"),
                              category: .clarity, reason: "Shorter.", check: .clarity, ruleID: "span:clarity",
                              severity: .suggestion, confidence: 0.8, alternatives: ["phrase"], canAutoApply: false)
        var list = FixList(text: text, edits: [])
        list.mergeReview([finding.reviewFix], source: .checks, checked: text, covered: [NSRange(location: 0, length: (text as NSString).length)])
        #expect(list.fixes.count == 1)
        #expect(list.fixes[0].checkID == "clarity")
        #expect(list.fixes[0].ruleID == "span:clarity")
        #expect(list.fixes[0].severity == .suggestion)
        #expect(list.fixes[0].confidence == 0.8)
        #expect(list.fixes[0].alternatives == ["phrase"])
        #expect(!list.fixes[0].canAutoApply)
    }

    @Test func runnerCachesParagraphs() async throws {
        let client = FakeClient { user, _ in
            user.contains("discuss about")
                ? #"{"fixes":[{"original":"discuss about","replacement":"discuss","type":"fluency","reason":"No about."}]}"#
                : #"{"fixes":[]}"#
        }
        let composer = ReviewComposer(checks: [FluencySpan()], client: client)
        let runner = CheckRunner()
        let text = "We will discuss about the results of the survey today.\n\nThe second paragraph is fine as it stands now."
        let r1 = try await runner.run([composer], on: CheckInput(text: text))
        #expect(r1.findings.count == 1)
        #expect(sub(text, r1.findings[0].edit.range) == "discuss about")
        #expect(r1.findings[0].category == .fluency)
        #expect(r1.covered.count == 2)
        #expect(client.calls.count == 2)
        // Only the changed paragraph goes again.
        let text2 = text.replacingOccurrences(of: "second", with: "other")
        let r2 = try await runner.run([composer], on: CheckInput(text: text2))
        #expect(client.calls.count == 3)
        #expect(r2.sent == 1)
        #expect(r2.findings.count == 1)
    }

    @Test func runnerKeepsDifferentCompositionsApart() async throws {
        let client = FakeClient { _, system in
            let type = system.contains("\"clarity\"") ? "clarity" : "fluency"
            return #"{"fixes":[{"original":"discuss about","replacement":"discuss","type":"\#(type)","reason":"Shorter."}]}"#
        }
        let runner = CheckRunner()
        let input = CheckInput(text: "We should discuss about the survey results with the whole team today.")
        let fluency = ReviewComposer(checks: [FluencySpan()], client: client)
        let combined = ReviewComposer(checks: [FluencySpan(), ClaritySpan()], client: client)
        #expect(fluency.descriptor.id != combined.descriptor.id)
        _ = try await runner.run([fluency], on: input)
        _ = try await runner.run([combined], on: input)
        #expect(client.calls.count == 2)
    }

    @Test func runnerReportsErrorsPerCheck() async throws {
        struct Failing: Check {
            var descriptor: CheckDescriptor { KernelTests.d("failing") }
            func run(_ input: CheckInput) async throws -> CheckOutput { throw ModelFailure(message: "bad key", fatal: true) }
        }
        let ok = Fixed(descriptor: Self.d(.inclusive), findings: [])
        let r = try await CheckRunner().run([Failing(), ok], on: CheckInput(text: "Hello there."))
        #expect(r.errors["failing"] == "bad key")
    }

    @Test func runnerKeepsCacheWarmAcrossPersonalDictionaryChangesAndDeduplicates() async throws {
        let client = FakeClient { user, _ in
            user.contains("discuss about")
                ? #"{"fixes":[{"original":"discuss about","replacement":"discuss","type":"fluency","reason":"No about."}]}"#
                : #"{"fixes":[]}"#
        }
        let composer = ReviewComposer(checks: [FluencySpan()], client: client)
        let runner = CheckRunner()
        let para = "We will discuss about the results of the survey today."
        let duplicated = para + "\n\n" + para
        let r1 = try await runner.run([composer], on: CheckInput(text: duplicated, lanes: 4))
        // Identical paragraphs share one request, yet produce findings in both paragraphs.
        #expect(client.calls.count == 1)
        #expect(r1.sent == 1)
        #expect(r1.findings.count == 2)

        // Adding a word to personalDictionary filters warm findings without re-querying the LLM.
        var ctx = CheckContext()
        ctx.personalDictionary = PersonalDictionary.parse("discuss")
        let r2 = try await runner.run([composer], on: CheckInput(text: para, context: ctx, lanes: 4))
        #expect(client.calls.count == 1)
        #expect(r2.sent == 0)
        #expect(r2.findings.isEmpty)
    }
}

@Suite struct RulesTests {
    @Test func readabilityScores() {
        let easy = ReadabilityCheck.analyse("The cat sat on the mat. It was warm. The sun was out.")
        let hard = ReadabilityCheck.analyse("Notwithstanding considerable methodological heterogeneity, the investigators "
            + "systematically characterised institutional determinants of organisational effectiveness.")
        #expect(easy.sentences == 3)
        #expect(easy.fleschEase > hard.fleschEase)
        #expect(hard.grade > easy.grade)
        #expect(TextUnits.syllables("cat") == 1)
        #expect(TextUnits.syllables("table") == 2)
        #expect(TextUnits.syllables("organisation") >= 4)
    }

    @Test func longSentencesAndPassive() {
        let long = Array(repeating: "word", count: 35).joined(separator: " ") + "."
        #expect(ReadabilityCheck.analyse(long).longSentences.count == 1)
        let text = "The report was written by the committee. We wrote the summary."
        let passive = ReadabilityCheck.passiveVoice(in: text)
        #expect(passive.count == 1)
        #expect(sub(text, passive[0]) == "was written")
    }

    @Test func readabilityIsInsightOnly() async throws {
        let text = "In order to finish, we utilize the tools."
        let out = try await ReadabilityCheck().run(CheckInput(text: text))
        #expect(out.findings.isEmpty)
        #expect(out.insights.first?.scores.first?.id == "readability")
    }

    @Test func repeatedWords() {
        let text = "Data shows data needs data cleaning."
        #expect(ReadabilityCheck.repeatedWords(in: text, offset: 0).count == 2)
    }

    @Test func inclusive() {
        let text = "The Chairman thanked mankind and the blacklist. Illegal immigrants arrived."
        let skill = BundledSkills.load().skills.first { $0.document.id == "inclusive-language" }!.check
        let f = skill.ruleFindings(in: text)
        #expect(f.map(\.edit.replacement) == ["Chair", "humankind", "blocklist", "Undocumented immigrants"])
        #expect(f.allSatisfy { $0.category == .inclusive })
        #expect(skill.ruleFindings(in: "The chairmanship ended.").isEmpty)
    }

    static let harvardDoc = """
    Taxes fund the NHS (Smith 2020). Others disagree (Jones and Brown 2019, p. 4). Recent work agrees (Lee, 2021).
    Patel (2018) argues the opposite (Khan & Ali 2017).

    References
    Jones, A. and Brown, B. 2019. Health funding. London: Routledge.
    Khan, C. and Ali, D. 2017. Public money. Bristol: Policy Press.
    Lee, E. 2021. Taxes. Journal of Policy 3(2), pp. 1-9.
    Smith, J. (2020). The NHS. Cardiff: UWP.
    Zed, Z. 2015. Unused source. Oxford: OUP.
    """

    @Test func citationsParse() {
        let text = Self.harvardDoc
        let (body, list) = CitationStyleCheck.split(text)
        let cites = CitationStyleCheck.citations(in: text, before: body)
        #expect(cites.map(\.author) == ["Smith", "Jones", "Lee", "Patel", "Khan"])
        #expect(cites.filter(\.commaBeforeYear).map(\.author) == ["Lee"])
        let entries = CitationStyleCheck.entries(in: text, list: list)
        #expect(entries.map(\.author) == ["Jones", "Khan", "Lee", "Smith", "Zed"])
        #expect(entries.filter(\.bracketedYear).map(\.author) == ["Smith"])
        #expect(CitationStyleCheck.dominantStyle(cites, entries) == .cardiffHarvard)
    }

    @Test func cardiffHarvardFindings() async throws {
        let text = Self.harvardDoc
        var ctx = CheckContext()
        ctx.citationStyle = .cardiffHarvard
        let out = try await CitationStyleCheck().run(CheckInput(text: text, context: ctx))
        let edits = out.findings.map { "\($0.edit.original)→\($0.edit.replacement)" }
        #expect(edits == [", → ", " & → and ", "(2020)→2020"])
        for f in out.findings { #expect(sub(text, f.edit.range) == f.edit.original) }
        let insight = try #require(out.insights.first)
        #expect(insight.highlights.contains { $0.kind == "missing-reference" && sub(text, $0.range).hasPrefix("Patel") })
        #expect(insight.highlights.contains { $0.kind == "uncited" && sub(text, $0.range).hasPrefix("Zed") })
        #expect(insight.scores.first?.value == 80)
    }

    @Test func apaFindings() async throws {
        let text = "One (Smith 2020). Two (Lee, 2021). Three (Kim & Park, 2019). Four (Roe and Doe, 2018)."
        var ctx = CheckContext()
        ctx.citationStyle = .apa
        let out = try await CitationStyleCheck().run(CheckInput(text: text, context: ctx))
        #expect(out.findings.map(\.edit.replacement) == [", ", " & "])
    }

    @Test func noStyleNoFindings() async throws {
        let out = try await CitationStyleCheck().run(CheckInput(text: "Only one (Smith, 2020) here."))
        #expect(out.findings.isEmpty)
    }

    @Test func formatter() {
        let r = CitationRecord(authors: [.init(given: "Jane Anne", family: "Smith"), .init(given: "Bo", family: "Lee")],
                               year: 2020, title: "Funding the NHS", container: "Health Policy", volume: "12", issue: "3",
                               pages: "45-67", doi: "10.1/abc")
        #expect(CitationFormatter.reference(r, style: .cardiffHarvard)
            == "Smith, J. A. and Lee, B. 2020. Funding the NHS. Health Policy, 12(3), pp. 45-67. Available at: https://doi.org/10.1/abc")
        #expect(CitationFormatter.reference(r, style: .apa).hasPrefix("Smith, J. A., & Lee, B. (2020). Funding the NHS."))
        #expect(CitationFormatter.inText(r, style: .cardiffHarvard, page: "4") == "(Smith and Lee 2020, p. 4)")
        #expect(CitationFormatter.inText(r, style: .apa) == "(Smith & Lee, 2020)")
        #expect(CitationFormatter.inText(r, style: .mla, page: "4") == "(Smith and Lee 4)")
    }
}

@Suite struct PersonalTests {
    @Test func styleGuide() {
        let g = StyleGuide.parse("# house style\ne-mail -> email\nutilise => use\nGitHub\n")
        #expect(g.rules.count == 2)
        #expect(g.glossary == ["GitHub"])
        let text = "Send an E-mail about github and GitHub; utilise it."
        let f = StyleGuideCheck.findings(in: text, guide: g)
        #expect(f.map(\.edit.replacement) == ["Email", "GitHub", "use"])
        #expect(f.allSatisfy { $0.category == .style })
    }

    @Test func dictionary() {
        let d = PersonalDictionary.parse("Grammar, Zhongpeng\nCardiff")
        let edits = [Edit(range: NSRange(location: 0, length: 7), original: "Grammar", replacement: "Mebook"),
                     Edit(range: NSRange(location: 8, length: 3), original: "teh", replacement: "the")]
        #expect(d.filter(edits, in: "Grammar teh").map(\.original) == ["teh"])
        #expect(d.filter([Edit(range: NSRange(location: 0, length: 11), original: "zhongpeng's", replacement: "his")], in: "zhongpeng's").isEmpty)
        #expect(d.filter([Edit(range: NSRange(location: 0, length: 10), original: "Cardiffian", replacement: "Welsh")], in: "Cardiffian").count == 1)
    }

    @Test func aDictionaryPhraseIsProtectedAsAWhole() {
        let d = PersonalDictionary.parse("Zhong Peng, open day\nCardiff")
        #expect(d.words == ["zhong peng", "open day", "cardiff"])
        let text = "I met Zhong  Peng and Peng at teh open day."
        let ns = text as NSString
        func edit(_ s: String, _ r: String, last: Bool = false) -> Edit {
            Edit(range: ns.range(of: s, options: last ? .backwards : []), original: s, replacement: r)
        }
        let kept = d.filter([edit("Peng", "Penguin"), edit("Peng", "Penguin", last: true), edit("teh", "the"), edit("day", "days")], in: text)
        #expect(kept.map(\.range.location) == [ns.range(of: "Peng", options: .backwards).location, ns.range(of: "teh").location])
    }

    @Test func snippets() {
        let s = Snippets.parse(";sig = Best wishes,\\nArthur\nbrb=be right back\nbad line")
        #expect(s.items.count == 2)
        let text = "Thanks ;sig"
        let e = s.expansion(in: text, caret: (text as NSString).length)
        #expect(e?.original == ";sig")
        #expect(e?.replacement == "Best wishes,\nArthur")
        #expect(e?.range == NSRange(location: 7, length: 4))
        #expect(s.expansion(in: "x;sig", caret: 5) == nil)
    }
}

@Suite struct AdvancedReviewCheckTests {
    @Test func advancedParagraphReviewUsesDeepSeekAndKeepsBasicPriority() async throws {
        let basic = "She have two cats."
        let long = "Although the committee had reviewed the plans carefully over several weeks, it still needed "
            + "to discuss funding, staffing, accessibility, and the final schedule before making a decision."
        let text = basic + " " + long
        let raw = try JSONSerialization.data(withJSONObject: ["fixes": [
            ["original": "She have two cats", "replacement": "She has two cats", "type": "grammar", "reason": "Agreement."],
            ["original": long, "replacement": "The committee reviewed the plans for several weeks. It still needed to resolve funding, staffing, accessibility and scheduling.", "type": "long_sentence", "reason": "Too long."],
        ], "ai_rate": ["score": 10, "sentences": []]])
        let client = FakeClient { _, _ in String(decoding: raw, as: UTF8.self) }
        let check = DeepSeekAdvancedCheck(client: client)
        let output = try await check.run(CheckInput(text: text))
        let base = Finding(
            edit: Edit(range: (text as NSString).range(of: "have"), original: "have", replacement: "has"),
            category: .grammar, reason: "Agreement.", check: .proofread)
        let merged = CheckRunner.merge([(0, [base]), (check.descriptor.priority, output.findings)])

        #expect(client.calls.count == 1 && client.calls[0].system == AdvancedCheck.system)
        #expect(check.descriptor.id == .dualReview && check.descriptor.privacy == .sendsTo(provider: "deepseek"))
        #expect(merged.map(\.check) == [.proofread, .dualReview])
        #expect(merged.map(\.category) == [.grammar, .clarity])
    }
}

@Suite struct LLMChecksTests {
    @Test func composedPromptIsFixedAndOrdered() {
        let client = FakeClient { _, _ in "{}" }
        let a = ReviewComposer(checks: [ToneSpan(target: .formal), FluencySpan(), ClaritySpan()], client: client)
        let b = ReviewComposer(checks: [ClaritySpan(), ToneSpan(target: .formal), FluencySpan()], client: client)
        #expect(a.system == b.system)
        let clarity = a.system.range(of: "\"clarity\"")!.lowerBound
        let tone = a.system.range(of: "\"tone\"")!.lowerBound
        #expect(clarity < tone)
        #expect(!a.system.contains("\"academic\""))
    }

    @Test func composerSendsDynamicWritingContextInUserMessage() async throws {
        let client = FakeClient { _, _ in #"{"fixes":[]}"# }
        let composer = ReviewComposer(checks: [ClaritySpan()], client: client)
        let context = CheckContext(variant: .uk, targetTone: .formal,
                                   styleGuide: StyleGuide.parse("e-mail -> email\nGrammar"),
                                   audience: "examiners", personalDictionary: PersonalDictionary(["Grammar"]))
        _ = try await composer.runParagraph(Self.doc, context: context)
        let user = try #require(client.calls.first?.user)
        #expect(user.contains("<writing_context>"))
        #expect(user.contains("British English"))
        #expect(user.contains("e-mail -> email"))
        #expect(user.contains("Audience: examiners"))
        #expect(user.contains("Grammar"))
        #expect(user.contains("<text>\(Self.doc)</text>"))
    }

    @Test func composerRoutesAndVerifies() {
        let composer = ReviewComposer(checks: [ClaritySpan(), ToneSpan(target: .friendly)], client: FakeClient { _, _ in "" })
        let text = "You must reply now. Visit https://x.org today. The results was good."
        let items = [
            SuggestedFix(original: "You must reply now.", replacement: "Could you reply soon?", type: "tone", reason: ""),
            SuggestedFix(original: "https://x.org", replacement: "the site", type: "clarity", reason: "x"),
            SuggestedFix(original: "results was", replacement: "results were", type: "grammar", reason: "x"),
            SuggestedFix(original: "not in text", replacement: "y", type: "clarity", reason: "x"),
        ]
        let f = composer.locate(items, in: text, protected: ProtectedTokens.ranges(in: text))
        #expect(f.count == 1)
        #expect(f[0].check == .tone)
        #expect(f[0].reason == "Closer to a friendly tone.")
    }

    @Test func translationNeedsChinese() {
        let composer = ReviewComposer(checks: [TranslateSpan()], client: FakeClient { _, _ in "" })
        let text = "The 实验 was a success."
        let f = composer.locate([SuggestedFix(original: "实验", replacement: "experiment", type: "translation", reason: ""),
                                 SuggestedFix(original: "success", replacement: "成功", type: "translation", reason: "")], in: text)
        #expect(f.map(\.edit.replacement) == ["experiment"])
        #expect(f[0].category == .translation)
    }

    @Test func translateSpanAcceptsAChineseParagraphWithAFewEnglishWords() async throws {
        let text = "今天meeting很成功，大家都很满意。"
        let translated = "Today's meeting went very well, and everyone was very satisfied."
        let client = FakeClient { _, _ in
            #"{"fixes":[{"original":"今天meeting很成功，大家都很满意。","replacement":"Today's meeting went very well, and everyone was very satisfied.","type":"translation","reason":""}]}"#
        }
        let composer = ReviewComposer(checks: [TranslateSpan()], client: client)
        let out = try await composer.runParagraph(text, context: CheckContext())
        #expect(out.sent == 1 && out.findings.count == 1)
        #expect(out.findings[0].edit.replacement == translated)
    }

    static let doc = "Moreover, technology is important in today's world. It shapes how we live and work. In conclusion, it changes everything for everyone everywhere."

    @Test func readerReactionsAndTone() async throws {
        let rr = ReaderReactionsCheck(client: FakeClient { _, _ in
            #"{"takeaways":["Tech matters."],"questions":["Which technology?"],"confusions":[{"quote":"it changes everything","note":"Too vague."}]}"#
        })
        let out = try await rr.run(CheckInput(text: Self.doc))
        #expect(out.insights[0].items == ["Takeaway: Tech matters.", "Question: Which technology?"])
        #expect(out.insights[0].highlights.first?.kind == "confusion")
        let tone = ToneDetectCheck(client: FakeClient { _, _ in #"{"tones":[{"name":"Formal","weight":0.8},{"name":"bogus","weight":1}],"sentences":[]}"# })
        let t = try await tone.run(CheckInput(text: Self.doc))
        #expect(t.insights[0].labels == [Insight.Label(name: "Formal", weight: 0.8)])
    }

    @Test func rubricNeedsRubric() async throws {
        let client = FakeClient { _, _ in #"{"grade":"2:1","percent":65,"criteria":[{"name":"Argument","score":60,"feedback":"Clear."}],"improve":["Cite more."]}"# }
        let g = RubricGraderCheck(client: client)
        #expect(try await g.run(CheckInput(text: Self.doc)).insights.isEmpty)
        var ctx = CheckContext()
        ctx.rubric = "Argument 50%, Sources 50%"
        let out = try await g.run(CheckInput(text: Self.doc, context: ctx))
        #expect(out.insights[0].scores.map(\.name) == ["Estimated grade", "Argument"])
        #expect(client.calls.last?.user.contains("<rubric>Argument") == true)
    }

    @Test func paraphrase() async throws {
        let p = ParaphraseCheck(client: FakeClient { _, _ in #"{"versions":["A","B","C"]}"# })
        let out = try await p.run(CheckInput(text: Self.doc))
        #expect(out.findings.first?.edit.replacement == "A")
        #expect(out.findings.first?.edit.range.length == (Self.doc as NSString).length)
        #expect(out.insights[0].items == ["A", "B", "C"])
    }
}

@Suite struct AIDetectionTests {
    static let machine = """
    In today's fast-paced world, technology plays a pivotal role in shaping how we live. Moreover, it serves as a \
    testament to human ingenuity, highlighting our ability to adapt. It is not just a tool, but a catalyst for \
    change. Furthermore, experts agree that it could potentially unlock new opportunities. Additionally, it fosters \
    a vibrant landscape of innovation. Ultimately, embracing it is crucial for a seamless future.
    """
    static let human = """
    I took the 7:40 train to Cardiff on Tuesday and it was late again, so I missed the first half of the lecture. \
    Sam lent me his notes. They were messy but the bit about the NHS budget made sense: most of the extra money \
    went to waiting lists, not to new staff. I still don't get why.
    """
    /// Non-native student writing: simple words, repetition, mistakes. Must not look machine-written.
    static let nonNative = """
    In my country the hospital is very busy. People wait very long time for see doctor. I think government must \
    give more money for hospital. If the government give more money, the people can see doctor more fast. This is \
    very important for people. Also the doctor is very tired because many people come.
    """

    @Test func signalsSeparateStyles() {
        let ai = AIStyleSignals.analyse(Self.machine)
        let human = AIStyleSignals.analyse(Self.human)
        let nn = AIStyleSignals.analyse(Self.nonNative)
        #expect(ai.score >= 50)
        #expect(human.score < 15)
        #expect(nn.score < 15)
        #expect(ai.kinds.isSuperset(of: [.lexical, .structural, .rhetorical]))
        #expect(ai.count("stock-transition") >= 3)
        #expect(ai.count("not-just-but") == 1)
        #expect(ai.count("ing-tail") == 1)
        #expect(!ai.flaggedSentences.isEmpty)
        #expect(nn.typeTokenRatio < human.typeTokenRatio)
    }

    @Test func oneKindAloneIsWeak() {
        let lexical = AIStyleSignals.analyse("The report is crucial and robust. We delve into the data and the landscape.")
        let residue = AIStyleSignals.analyse("Great question! Here is the answer you need. I hope this helps.")
        #expect(lexical.kinds == [.lexical])
        #expect(residue.score > lexical.score)
        #expect(residue.score >= 40)
    }

    @Test func datesInBracketsAreNotCitations() async throws {
        let text = "It opened last year (June 2020) and grew (Smith 2020)."
        #expect(CitationStyleCheck.citations(in: text, before: (text as NSString).length).map(\.author) == ["Smith"])
    }

    @Test func politePhrasesAreNotProof() {
        let email = "Hi Sam, thanks for sending the draft over on Monday. I read it on the train and marked two places where the "
            + "dates look wrong. I'm happy to help with the budget table too, so let me know if you want to go through it."
        let paper = "The raw interview transcripts are not publicly available because participants did not consent to their "
            + "release. Summary tables are included in the appendix, and the coding scheme is described in section three."
        for text in [email, paper] {
            let r = AIStyleSignals.analyse(text)
            #expect(!r.kinds.contains(.residue))
            #expect(AIRateScale.blend(local: r, judge: 10, quoted: true) < 30)
        }
        #expect(!AIJudgeCheck.patternIDs.contains("assistant-courtesy"))
    }

    @Test func aWordRemovedFromTheDictionaryBringsFindingsBack() async throws {
        struct Counting: ParagraphCheck {
            let runs: Counter
            var descriptor: CheckDescriptor {
                CheckDescriptor(id: "counting", output: .findings, scope: .paragraph, trigger: .asYouType, engine: .rules,
                                privacy: .staysOnMac)
            }
            func runParagraph(_ paragraph: String, context: CheckContext) async throws -> CheckOutput {
                await runs.add()
                let r = (paragraph as NSString).range(of: "teh")
                // Validated against the dictionary of the run, as the LLM checks do.
                guard !context.personalDictionary.words.contains("teh") else { return CheckOutput() }
                return CheckOutput(findings: [Finding(edit: Edit(range: r, original: "teh", replacement: "the"),
                                                      category: .spelling, reason: "", check: "counting")])
            }
        }
        actor Counter { var n = 0; func add() { n += 1 } }
        let runs = Counter(), runner = CheckRunner(), check = Counting(runs: runs)
        let runFor: ([String]) async throws -> Int = { words in
            let input = CheckInput(text: "I saw teh cat.", context: CheckContext(
                personalDictionary: PersonalDictionary(words)))
            let result = try await runner.run([check], on: input)
            return result.findings.count
        }
        #expect(try await runFor(["teh"]) == 0)
        #expect(try await runFor([]) == 1)
        #expect(await runs.n == 2)
        // Adding a word only filters the cached answer.
        #expect(try await runFor(["teh"]) == 0)
        #expect(await runs.n == 2)
    }

    @Test func humanizerPatterns() {
        let r = AIStyleSignals.analyse("Here's the thing: despite its rich history, the town faces challenges. "
            + "Nestled in the heart of Wales, it is breathtaking. Contact [Your Name] for details.")
        for id in ["staging", "challenges-formula", "placeholder"] { #expect(r.count(id) == 1, "\(id)") }
        #expect(r.count("sales-language") == 2)
        #expect(AIStyleSignals.analyse(Self.nonNative).hits.isEmpty)
    }

    @Test func hitRangesAreWords() throws {
        let text = "It works. Moreover, it is fast."
        let r = AIStyleSignals.analyse(text)
        let hit = try #require(r.hits.first { $0.pattern == "stock-transition" })
        #expect(sub(text, hit.range) == "Moreover")
    }

    @Test func judgeBlendsAndRewrites() async throws {
        let client = FakeClient { user, system in
            #expect(user.hasPrefix("Local signals: "))
            #expect(system.contains("non-native"))
            return #"{"score": 90, "confidence": 1, "reason": "Stock phrasing.", "sentences": [{"quote": "It is not just a tool, but a catalyst for change.", "patterns": ["not-just-but", "bogus"], "rewrite": "It changes how we work."}]}"#
        }
        let out = try await AIJudgeCheck(client: client).run(CheckInput(text: Self.machine))
        let i = try #require(out.insights.first)
        let local = AIStyleSignals.analyse(Self.machine)
        #expect(i.scores[0].value == Double(AIRateScale.blend(local: local, judge: 90, quoted: true)))
        #expect(i.highlights.first?.note == "not-just-but")
        #expect(out.findings.map(\.category) == [.aiStyle])
        #expect(out.findings[0].edit.replacement == "It changes how we work.")
    }

    @Test func aJudgeWithoutQuotesOrLocalSignsCannotSayStrong() throws {
        let judge = AIJudgeCheck(client: FakeClient { _, _ in "" })
        func score(_ text: String, _ json: [String: Any]) throws -> Double {
            try #require(judge.parse(json, input: CheckInput(text: text)).insights.first?.scores.first?.value)
        }
        let quote: [String: Any] = ["quote": "They were messy but the bit about the NHS budget made sense: most of the extra money went to waiting lists, not to new staff.", "risk": 99]
        #expect(try score(Self.human, ["score": 100, "confidence": 1, "sentences": [quote]]) < 65)
        #expect(try score(Self.human, ["score": 100, "confidence": 1, "sentences": [["quote": "Never written.", "risk": 99]]]) < 15)
        #expect(try score(Self.nonNative, ["score": 100, "confidence": 1, "sentences": []]) < 15)
        #expect(try score(Self.machine, ["score": 100, "confidence": 1, "sentences": [["quote": "It is not just a tool, but a catalyst for change."]]]) >= 65)
        // Every sentence gets a rate; under 150 words it is marked as uncertain.
        let note = judge.parse(["score": 90], input: CheckInput(text: "This short note is about the plan for Monday."))
        #expect(note.insights.first?.scores.first?.detail.contains("Low confidence") == true)
        let detail = judge.parse(["score": 10, "human": ["Sam lent me his notes.", "invented"]], input: CheckInput(text: Self.human)).insights[0]
        #expect(detail.scores[0].detail.contains("Low confidence"))
        #expect(detail.items.contains("Reads human: “Sam lent me his notes.”"))
    }

    @Test func modernAIFingerprintsAndBoldLeadTemplates() {
        let modernAI = """
        The result? Teams streamline workflows and elevate collaboration across every department.
        It's not about speed—it's about clarity, consistency, and scalability.
        Whether you're a solo founder or an enterprise architect, this approach builds speed, reliability, and security, ensuring long-term success.

        - **Clarity:** Keeps everyone aligned on goals.
        - **Speed:** Cuts manual overhead across releases.
        - **Scale:** Adapts to growing teams with minimal friction.
        """
        let r = AIStyleSignals.analyse(modernAI)
        #expect(r.score >= 55)
        #expect(r.count("rhetorical-setup") >= 1)
        #expect(r.count("not-just-but") >= 1)
        #expect(r.count("rule-of-three") >= 2)
        #expect(r.count("false-range") >= 1)
        #expect(r.count("bold-lead-list") == 3)
        #expect(r.count("ing-tail") >= 1)
        #expect((r.kindScores[.structural] ?? 0) > 0)
        #expect((r.kindScores[.lexical] ?? 0) > 0)
    }

    @Test func fittedModelIsBundledAndCoversEveryMeasurement() throws {
        let model = try #require(AIStyleModel.bundled)
        #expect(Set(model.features.keys) == Set(AIStyleFeatures.names))
        #expect(model.terms.count > 5000)
        for words in [50, 150, 400] { #expect(model.some.value(words: words) < model.strong.value(words: words)) }
        // Varied sentences and simple wording lower the score.
        #expect(try #require(model.features["sentenceVariation"]).weight <= 0)
        #expect(try #require(model.features["functionWords"]).weight <= 0)
        let ai = AIStyleSignals.analyse(Self.machine)
        #expect(ai.measured?.values.count == AIStyleFeatures.names.count)
        #expect(!ai.reasons.isEmpty)
        #expect(AIStyleSignals.analyse(Self.nonNative).reasons.isEmpty)
    }

    @Test(arguments: [
        "The bridge opened in 1932 :contentReference[oaicite:0]{index=0} and it still carries trains today.",
        "The bridge opened in 1932 and it still carries trains today. citeturn0search0",
        "The bridge opened in 1932 and it still carries trains today【4†source】.",
        "The bridge opened in 1932, as the page at https://example.org/bridge?utm_source=chatgpt.com says.",
        "[cite_start]The bridge opened in 1932 and it still carries trains today [cite: 3, 12].",
    ])
    func whatAChatToolLeavesInPastedTextIsProofAndIsNamed(_ text: String) {
        let r = AIStyleSignals.analyse(text)
        #expect(r.kinds.contains(.residue) && r.score >= AIRateScale.strongFrom)
        #expect(r.reasons.first?.hasPrefix("a chat tool's mark") == true)
        #expect(AIRateScale.blend(local: r, judge: 0, quoted: true) >= AIRateScale.strongFrom)
    }

    @Test(arguments: [
        "Editors look for “oaicite” in articles that people paste from a chat window.",
        "Editors look for \"turn0search0\" in articles that people paste from a chat window.",
        "Editors look for `contentReference[oaicite:0]` in articles that people paste.",
        "The bot answered \"As an AI language model, I cannot help\" and closed the window.",
        "We tested ChatGPT as an AI language model for schools, and it did well in spelling.",
        "It’s her turn to search – “don’t wait”, she said, and used a no\u{00A0}break space.",
        "See https://example.org/?utm_source=newsletter for the dates of the next meeting.",
    ])
    func aQuotedOrDiscussedMarkIsNoProof(_ text: String) {
        #expect(!AIStyleSignals.analyse(text).kinds.contains(.residue))
    }

    @Test func aLongTextIsRatedByItsPassages() throws {
        #expect(AIStyleFeatures.passages(Self.human).isEmpty)
        func words(_ text: String) -> Int { TextUnits.words(in: text).count }
        let human = Array(repeating: Self.human, count: 1 + 700 / words(Self.human)).joined(separator: "\n")
        let machine = Array(repeating: Self.machine, count: 1 + 700 / words(Self.machine)).joined(separator: "\n")
        let passages = AIStyleFeatures.passages(human)
        #expect(passages.count >= 3 && passages.allSatisfy { $0.words >= AIStyleFeatures.passageWords / 3 })
        #expect(abs(passages.reduce(0) { $0 + $1.words } - (try #require(AIStyleFeatures.measure(human))).words) <= 3)
        // One half written by a machine shows in the rate of the whole.
        let model = try #require(AIStyleModel.bundled)
        let mixed = human + "\n" + machine
        let m = try #require(AIStyleFeatures.measure(mixed))
        #expect(model.score(m, passages: AIStyleFeatures.passages(mixed)) > AIStyleSignals.analyse(human).score)
        #expect(AIStyleSignals.analyse(machine).score >= AIRateScale.someFrom)
    }

    @Test func aReasonIsNamedOnceAndLeavesRoomForTheNext() throws {
        let feature = AIStyleModel.Feature(weight: 1, mean: 0, sd: 1)
        let model = AIStyleModel(features: Dictionary(uniqueKeysWithValues: AIStyleFeatures.names.map { ($0, feature) }),
                                 terms: ["pivotal": 900, "testament": 800], bias: 0,
                                 some: .init(base: 2, slope: 0), strong: .init(base: 5, slope: 0))
        // The two measurements of variety share one wording; commas come after them.
        let measured: [String: Double] = ["variety": 3, "singleWords": 2.5, "commas": 2, "pairs": 1]
        let m = AIStyleFeatures.Measured(tokens: ["pivotal", "testament"], values: AIStyleFeatures.names.map { measured[$0] ?? 0 }, words: 2)
        #expect(model.reasons(m) == ["words that chat models favor (“pivotal”, “testament”)", "hardly any word is repeated", "many commas"])
    }

    @Test func theJudgeIsNotAskedWhenThereIsNothingToRate() async throws {
        let client = FakeClient { _, _ in #"{"score": 90, "sentences": []}"# }
        let short = "Hello."
        // The code counts as no words of prose, so the answer would be thrown away.
        let mostlyCode = short + "\n`" + String(repeating: "alpha beta gamma ", count: 20) + "`"
        for text in [short, mostlyCode] {
            #expect(!AIRateScale.canRate(text))
            let out = try await AIJudgeCheck(client: client).run(CheckInput(text: text))
            #expect(out.insights.isEmpty && out.sent == 0)
        }
        #expect(client.calls.isEmpty)
    }

    @Test(arguments: [
        """
        Research assistant, Cardiff University, 2021–2023. Python, R, MATLAB, SQL, Git. Led survey design, data cleaning, \
        regression analysis, report writing. Teaching assistant, statistics, calculus, linear algebra. Marked coursework, ran \
        weekly tutorials, supported thirty students. Awards: departmental prize, travel grant, best poster. Languages: English, \
        Mandarin, basic Welsh. Interests: climbing, photography, chess, baking bread, cycling, volunteering, gardening.
        """,
        """
        Brown, A. and Lee, K. 2019. Urban flooding and household resilience in coastal cities. Journal of Hydrology 412(3), pp. 45–61.
        Chen, L., Patel, R. and Owen, S. 2021. Rainfall intensity, drainage capacity and street design. Water Research 188, pp. 116–130.
        Davies, M. 2018. Planning for floods: policy, practice and people. Cardiff: University of Wales Press.
        Evans, T. and Morgan, J. 2020. Community responses to river flooding in south Wales. Environment and Planning 52(7), pp. 1301–1322.
        """,
    ])
    func listsAndReferencesArentMeasured(text: String) {
        let r = AIStyleSignals.analyse(text)
        #expect(r.words >= AIRateScale.minWords)
        #expect(r.measured == nil)
        #expect(r.score < AIRateScale.someFrom)
    }

    @Test func masksCodeBlocksAndProtectsAcademicAndHumanWriting() {
        // Real human academic prose with standard transitions, citations, and concrete stats must stay low.
        let academic = """
        Moreover, hospital admission rates rose 14.2% between 2019 and 2023 (Smith, 2024). \
        Furthermore, the regression model confirmed a statistically significant effect (p < 0.01) across 18 clinics [1, 2]. \
        Overall, these findings match earlier field audits in Cardiff (Jones & Lee, 2022, p. 14).
        """
        let acadGeneral = AIStyleSignals.analyse(academic, domain: .general)
        let acadDomain = AIStyleSignals.analyse(academic, domain: .academic)
        #expect(acadDomain.score <= acadGeneral.score)
        #expect(acadDomain.score < 20)
        #expect(acadDomain.humanGroundings >= 4)

        // Code blocks with em dashes or AI-like words inside code must not pollute prose AI score.
        let withCode = """
        Here is the fix I pushed at 9:15 for the login handler:

        ```swift
        // Crucial — delve — tapestry — pivotal — streamline — elevate
        let url = "https://example.com/delve-into-tapestry"
        ```

        Let me know if it still fails on your Mac.
        """
        let codeReport = AIStyleSignals.analyse(withCode)
        #expect(codeReport.score < AIRateScale.someFrom)
        #expect(codeReport.count("ai-vocabulary") == 0)
        #expect(codeReport.count("em-dash") == 0)
    }

    @Test func theBlendFollowsTheLocalModel() {
        // DeepSeek moves the rate by 20 points at most and can't raise it without a quote.
        let human = AIStyleSignals.analyse(Self.human)
        #expect(AIRateScale.blend(local: human, judge: 100, quoted: true) <= human.score + 20)
        #expect(AIRateScale.blend(local: human, judge: 100, quoted: false) == human.score)
        let machine = AIStyleSignals.analyse(Self.machine)
        #expect(AIRateScale.blend(local: machine, judge: 0, quoted: true) < machine.score)

        // Chat leftovers are strong at any length, whatever DeepSeek says.
        let residue = AIStyleSignals.analyse("Great question! As an AI language model, I hope this helps you finish the draft.")
        #expect(AIRateScale.blend(local: residue, judge: 20, quoted: true) >= AIRateScale.strongFrom)
    }

    @Test func aShortTextGetsARateButNeverStrong() {
        let short = "Moreover, it serves as a testament to human ingenuity, highlighting our enduring ability to adapt."
        #expect(AIRateScale.canRate(short) && AIStyleSignals.analyse(short).measured != nil)
        #expect(AIRateScale.capped(100, words: 49, residue: false) < AIRateScale.strongFrom)
        #expect(AIRateScale.capped(100, words: 50, residue: false) == 100)
        #expect(AIRateScale.capped(100, words: 10, residue: true) == 100)
        #expect(!AIRateScale.canRate("Hello there"))
    }

    @Test func howAMarkIsTypedMakesNoDifference() {
        let typed = AIStyleFeatures.tokens(in: "It's “fine” -- really... Well-known, 3-4 times - yes.")
        #expect(typed == AIStyleFeatures.tokens(in: "It’s \"fine\" — really… Well‑known, 3–4 times – yes."))
        #expect(AIStyleFeatures.tokens(in: "We met Sam in Cardiff on 12 May. Sam left.")
            == ["we", "met", "A", "in", "A", "on", "0", "A", ".", "sam", "left", "."])
    }

    @Test func sentenceRiskTiersClusteringAndSafeguards() {
        // Mixed paragraph: clean human sentence, single buzzword (low), antithesis medium sentence,
        // and multi-family high-risk AI sentence + new meta-commentary / anaphoric-summary patterns.
        let mixed = """
        I took the 7:40 train to Cardiff and missed the first slide. \
        The report is crucial for the committee. \
        It is not just a budget update, but a change in policy. \
        Moreover, it is worth noting that this plays a pivotal role in a vibrant landscape, underscoring our overarching goals. \
        This underscores the key takeaways for everyone.
        """
        let r = AIStyleSignals.analyse(mixed)
        #expect(r.sentenceAssessments.count == 5)
        // Sentence 0: pure concrete human sentence stays 0 (low) even next to risky sentences.
        #expect(r.sentenceAssessments[0].score == 0)
        #expect(r.sentenceAssessments[0].level == .low)
        #expect(r.sentenceAssessments[0].clusterBoost == 0)
        // Sentence 1: single isolated buzzword stays low risk.
        #expect(r.sentenceAssessments[1].level == .low)
        // Sentence 2: single antithesis template is medium risk.
        #expect(r.sentenceAssessments[2].level == .medium)
        // Sentence 3: cross-family AI cluster is high risk.
        #expect(r.sentenceAssessments[3].level == .high)
        #expect(r.sentenceAssessments[3].score >= 65)
        #expect(r.count("meta-commentary") == 1)
        // Sentence 4: anaphoric-summary + vague-head-noun + neighbor cluster boost -> high risk.
        #expect(r.count("anaphoric-summary") == 1)
        #expect(r.count("vague-head-noun") == 1)
        #expect(r.sentenceAssessments[4].clusterBoost > 0)
        #expect(r.sentenceAssessments[4].level == .high)

        // Human & non-native writing must have zero high/medium-risk sentences.
        #expect(AIStyleSignals.analyse(Self.human).riskySentences.isEmpty)
        #expect(AIStyleSignals.analyse(Self.nonNative).riskySentences.isEmpty)

        // Academic sentence with standard transition + citations/metrics stays low risk.
        let acad = "Moreover, hospital admission rates rose 14.2% between 2019 and 2023 (Smith, 2024)."
        let acadReport = AIStyleSignals.analyse(acad, domain: .academic)
        #expect(acadReport.sentenceAssessments.first?.level == .low)

        // Chatbot residue forces immediate high-risk sentence level (>= 78).
        let residue = AIStyleSignals.analyse("As an AI language model, I cannot verify your local file.")
        #expect(residue.sentenceAssessments.first?.level == .high)
        #expect((residue.sentenceAssessments.first?.score ?? 0) >= 78)
    }

    @Test func judgeProducesTieredSentenceRiskHighlights() async throws {
        let text = """
        I left the office at 5:15 before the rain started. \
        It is not just a minor update, but a shift in how we schedule. \
        Moreover, it serves as a testament to human ingenuity, highlighting our ability to adapt. \
        Sam and I will try the new plan for two weeks and then ask the team what they think of it.
        """
        let client = FakeClient { _, _ in
            #"""
            {
              "score": 68,
              "confidence": 0.9,
              "reason": "Mixed draft with two template-heavy sentences.",
              "sentences": [
                {
                  "quote": "It is not just a minor update, but a shift in how we schedule.",
                  "risk": 48,
                  "patterns": ["not-just-but"],
                  "rewrite": "This changes how we set the schedule."
                },
                {
                  "quote": "Moreover, it serves as a testament to human ingenuity, highlighting our ability to adapt.",
                  "risk": 92,
                  "patterns": ["stock-transition", "copula-avoidance", "ing-tail"],
                  "rewrite": "It also shows how well people adapt."
                }
              ]
            }
            """#
        }
        let out = try await AIJudgeCheck(client: client).run(CheckInput(text: text))
        let insight = try #require(out.insights.first)
        #expect(insight.highlights.count == 2)
        #expect(insight.highlights[0].kind == "ai-medium")
        #expect((insight.highlights[0].score ?? 0) >= 35 && (insight.highlights[0].score ?? 0) < 65)
        #expect(insight.highlights[1].kind == "ai-high")
        #expect((insight.highlights[1].score ?? 0) >= 65)
    }

    @Test func humanizeSpanRoutes() {
        let composer = ReviewComposer(checks: [HumanizeSpan(), FluencySpan()], client: FakeClient { _, _ in "" })
        #expect(composer.system.contains("\"aistyle\""))
        let text = "We delve into the rich tapestry of data."
        let f = composer.locate([SuggestedFix(original: "delve into the rich tapestry of", replacement: "look at the", type: "aistyle", reason: "")], in: text)
        #expect(f.first?.category == .aiStyle)
        #expect(f.first?.check == .aiStyle)
    }

    @Test func shingles() {
        #expect(Shingles.containment(of: "Taxation is the fairest way to fund the NHS.",
                                     in: "We argue that taxation is the fairest way to fund the NHS in Wales.") == 1)
        #expect(Shingles.containment(of: "Completely different words here today.", in: "Nothing in common at all") == 0)
    }

    @Test func distinctivePicks() {
        let text = "Funding rose by 4% in 2019. It was a good year."
        let picks = DistinctiveSentences.parse(["picks": [["quote": "Funding rose by 4% in 2019.", "query": "NHS funding 2019"],
                                                          ["quote": "missing", "query": "x"]]], text: text)
        #expect(picks.count == 1)
        #expect(picks[0].range == NSRange(location: 0, length: 27))
    }

    @Test func insightsOffWhileTyping() async throws {
        let text = "In order to win, the report was written by the team."
        let off = try await ReadabilityCheck().run(CheckInput(text: text, insights: false))
        let on = try await ReadabilityCheck().run(CheckInput(text: text))
        #expect(off.insights.isEmpty)
        #expect(off.findings == on.findings)
        #expect(on.insights[0].scores.map(\.id) == ["readability", "clarity"])
        let c = DocumentScores.correctness(findings: on.findings, text: text)
        // 10 points per suggestion per 100 words.
        #expect(c.value == max(0, (100 - Double(on.findings.count) / 11 * 1000).rounded()))
        #expect(DocumentScores.correctness(findings: [], text: text).value == 100)
    }

    @Test func spanSectionsAreTheDualReviewsOwn() {
        #expect(AdvancedCheck.system.contains(ClaritySpan().instruction))
        #expect(AdvancedCheck.system.contains(AcademicSpan().instruction))
        #expect(AdvancedCheck.system.contains(TranslateSpan().instruction))
    }

    @Test func mergeUsesConflictArbiterSoErrorsBeatHigherPrioritySuggestions() {
        let error = Finding(edit: Edit(range: NSRange(location: 0, length: 5), original: "aaaaa", replacement: "fixed"),
                            category: .grammar, reason: "Grammar", check: .proofread, severity: .error)
        let suggestion = Finding(edit: Edit(range: NSRange(location: 0, length: 5), original: "aaaaa", replacement: "polished"),
                                 category: .clarity, reason: "Clarity", check: .clarity, severity: .suggestion, isRemote: true)
        let merged = CheckRunner.merge([(0, [error]), (25, [suggestion])])
        #expect(merged.count == 1)
        #expect(merged[0].check == .proofread)
        #expect(merged[0].edit.replacement == "fixed")
        #expect(merged[0].alternatives == ["polished"])
    }

    @Test func insightShiftedPreservesHighlightScore() {
        let original = Insight(check: .aiRate, highlights: [
            Insight.Highlight(range: NSRange(location: 2, length: 10), kind: "ai-high", note: "stock", score: 78)
        ])
        let shifted = original.shifted(by: 15)
        #expect(shifted.highlights.count == 1)
        #expect(shifted.highlights[0].range == NSRange(location: 17, length: 10))
        #expect(shifted.highlights[0].score == 78)
        #expect(shifted.highlights[0].note == "stock")
    }

    @Test func aiJudgeClampsHugeScoresWithoutTrapping() {
        struct DummyJSON: JSONCompleting {
            func complete(user: String, system: String, json: Bool, maxTokens: Int, outputLimit: Int) async throws -> ModelReply {
                ModelReply(text: "{}", truncated: false)
            }
        }
        let text = String(repeating: "This sentence explains the methodology clearly and thoroughly. ", count: 8)
        let judge = AIJudgeCheck(client: DummyJSON())
        let huge: [String: Any] = [
            "score": 1e30,
            "confidence": 1.5,
            "sentences": [["quote": "This sentence explains the methodology clearly and thoroughly.", "risk": 1e30, "patterns": []]]
        ]
        let out = judge.parse(huge, input: CheckInput(text: text))
        #expect(out.insights.count == 1)
        #expect((out.insights[0].scores.first?.value ?? -1) <= 100)
        let nanOut = judge.parse(["score": "NaN"], input: CheckInput(text: text))
        #expect(nanOut.insights.isEmpty)
    }

    @Test func failedParagraphCheckDoesNotMarkParagraphCovered() async throws {
        struct FailingParagraphCheck: ParagraphCheck {
            var descriptor: CheckDescriptor {
                CheckDescriptor(id: .clarity, output: .findings, scope: .paragraph, trigger: .asYouType,
                                engine: .rules, privacy: .staysOnMac)
            }
            func runParagraph(_ paragraph: String, context: CheckContext) async throws -> CheckOutput {
                CheckOutput(failed: 1, sent: 1)
            }
        }
        let runner = CheckRunner()
        let res = try await runner.run([FailingParagraphCheck()], on: CheckInput(text: "First paragraph.\n\nSecond paragraph."))
        #expect(res.failed == 2)
        #expect(res.covered.isEmpty)
    }

    @Test func citationStyleCheckIgnoresProtectedCodeBlocks() async throws {
        let text = """
        Regular text cites (Smith, 2020).

        ```
        let sample = "(Jones 2021)"
        ```
        """
        let res = try await CitationStyleCheck().run(CheckInput(text: text, context: CheckContext(citationStyle: .apa)))
        #expect(res.findings.isEmpty)
    }
}
