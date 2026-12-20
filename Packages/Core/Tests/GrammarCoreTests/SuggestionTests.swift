import Foundation
import Testing
@testable import GrammarCore

@Suite struct SuggestionValidatorTests {
    private func edit(_ original: String, _ replacement: String, in text: String) -> Edit {
        Edit(range: (text as NSString).range(of: original), original: original, replacement: replacement)
    }

    @Test func preservesNumbersCitationsNamesAndPersonalWords() {
        let numbers = "Sales rose 12.5% in 2024."
        #expect(SuggestionValidator.validate(edit("rose 12.5%", "increased 12.5%", in: numbers),
                                             category: .clarity, in: numbers).isValid)
        #expect(SuggestionValidator.validate(edit("rose 12.5%", "increased 15.2%", in: numbers),
                                             category: .clarity, in: numbers).issue == .numberChanged)

        let citation = "The result was confirmed (Smith, 2024)."
        #expect(SuggestionValidator.validate(edit("confirmed (Smith, 2024)", "confirmed (Jones, 2024)", in: citation),
                                             category: .clarity, in: citation).issue == .citationChanged)

        let name = "We met on Monday."
        #expect(SuggestionValidator.validate(edit("met on Monday", "met yesterday", in: name),
                                             category: .clarity, in: name).issue == .properNameChanged)

        let word = "The qwerty build works."
        #expect(SuggestionValidator.validate(edit("qwerty build", "different build", in: word),
                                             category: .clarity, in: word,
                                             protectedWords: ["qwerty"]).issue == .personalWordChanged)
    }

    @Test func restoresVariantAndRejectsRespellingOnlyEdit() {
        let text = "The colour is nice."
        let result = SuggestionValidator.validate(edit("colour", "color", in: text), category: .spelling, in: text)
        #expect(result.issue == .spellingVariantOnly && result.edit == nil)

        let mixed = edit("colour is nice", "color is good", in: text)
        let restored = SuggestionValidator.validate(mixed, category: .spelling, in: text)
        #expect(restored.edit?.replacement == "colour is good")
    }

    @Test func translationShapeAndProtectedRanges() {
        let text = "The 实验 showed a clear effect."
        #expect(SuggestionValidator.validate(edit("实验", "experiment", in: text),
                                             category: .translation, in: text).isValid)
        #expect(SuggestionValidator.validate(edit("实验", "试验", in: text),
                                             category: .translation, in: text).issue == .translationShape)
        #expect(SuggestionValidator.validate(edit("showed", "shows", in: text),
                                             category: .grammar, in: text,
                                             protected: [(text as NSString).range(of: "showed")]).issue == .protectedToken)

        let mixed = "我们用 iPhone 记录了这次实验。"
        let protected = ProtectedTokens.ranges(in: mixed)
        #expect(SuggestionValidator.validate(edit(mixed, "We recorded this experiment using iPhone.", in: mixed),
                                             category: .translation, in: mixed, protected: protected).isValid)
        #expect(SuggestionValidator.validate(edit(mixed, "We recorded this experiment using a phone.", in: mixed),
                                             category: .translation, in: mixed, protected: protected).issue == .protectedToken)
    }

    @Test func translationAllowsNaturalEnglishExpansionDatesAndMixedCasing() {
        // Long Chinese paragraph (~72 UTF-16 chars) expanding >4.5x into ~340 UTF-16 English chars (past the old 3x+80 cap) must pass.
        let longChinese = "今天我们要详细讨论下个季度的产品路线图、核心技术架构升级方案以及海外用户的最新反馈整理，请大家在会议开始前提前准备好各自的汇报材料、风险评估与关键数据。"
        let longEnglish = "Today we are going to discuss next quarter's product roadmap, the core technical architecture upgrade plan, and our latest compilation of overseas customer feedback in thorough detail, so please prepare your individual presentation materials, risk assessments, and key performance metrics well before the meeting begins."
        #expect(longEnglish.utf16.count > longChinese.utf16.count * 3 + SuggestionValidator.maxGrowthUTF16)
        #expect(SuggestionValidator.validate(edit(longChinese, longEnglish, in: longChinese),
                                             category: .translation, in: longChinese).isValid)

        // Chinese date/time/small count conversions ("3月15日", "下午3点", "2次") must pass.
        let dateText = "我们3月15日下午3点开会，之前已经做了2次测试。"
        let dateEnglish = "We will meet on March 15 at 3:00 PM; we have already run two tests."
        #expect(SuggestionValidator.validate(edit(dateText, dateEnglish, in: dateText),
                                             category: .translation, in: dateText).isValid)

        // Corrupted invariant numbers (years, percentages) must still be rejected.
        let metricText = "2026年营收增长了12.5%。"
        #expect(SuggestionValidator.validate(edit(metricText, "Revenue grew by 12.5% in 2026.", in: metricText),
                                             category: .translation, in: metricText).isValid)
        #expect(SuggestionValidator.validate(edit(metricText, "Revenue grew by 18.0% in 2026.", in: metricText),
                                             category: .translation, in: metricText).issue == .numberChanged)

        // Mixed-case English noun inside Chinese lowercased in English ("Meeting" → "meeting") passes,
        // while swapping a brand or acronym is still rejected.
        let mixedCase = "今天Meeting讨论了NASA的进度。"
        #expect(SuggestionValidator.validate(edit(mixedCase, "Today's meeting discussed NASA's progress.", in: mixedCase),
                                             category: .translation, in: mixedCase).isValid)
        #expect(SuggestionValidator.validate(edit(mixedCase, "Today's meeting discussed ESA's progress.", in: mixedCase),
                                             category: .translation, in: mixedCase).issue == .properNameChanged)
    }

    @Test func wholeParagraphFacts() {
        let original = "Dr Alice Smith reported 40 cases in 2024 (Smith, 2024)."
        #expect(SuggestionValidator.preservesFacts(
            original: original,
            replacement: "Dr Alice Smith reported 40 cases in 2024 (Smith, 2024)."))
        #expect(!SuggestionValidator.preservesFacts(
            original: original,
            replacement: "Dr Alice Smith reported 41 cases in 2024 (Smith, 2024)."))
        #expect(!SuggestionValidator.preservesFacts(
            original: original,
            replacement: "Dr Alice Smith reported 40 cases in 2024."))
    }
}

@Suite struct StructuredSuggestionTests {
    @Test func advancedReplyReadsRankingMetadata() throws {
        let raw = #"{"fixes":[{"original":"a lot of","replacement":"many","type":"academic","reason":"Concise.","severity":"suggestion","confidence":0.63,"alternatives":["much","numerous"],"needs_review":true}]}"#
        let reply = try #require(AdvancedReply.parse(raw))
        let item = try #require(reply.items.first)
        #expect(item.severity == .suggestion)
        #expect(item.confidence == 0.63)
        #expect(item.alternatives == ["much", "numerous"])
        #expect(!item.canAutoApply)
    }

    @Test func promptOnlyRequestsEnabledKinds() {
        let grammarOnly = AdvancedCheck.system(for: [.grammar], includeAIRate: false)
        #expect(grammarOnly.contains("\"grammar\""))
        #expect(!grammarOnly.contains("\"clarity\""))
        #expect(!grammarOnly.contains("\"ai_rate\""))
        #expect(AdvancedCheck.system(for: Set(AdvancedFixKind.allCases), includeAIRate: true) == AdvancedCheck.system)
    }

    @Test func contextBlockIsBoundedAndStable() {
        let context = AdvancedPromptContext(variant: .uk, audience: "examiners", targetTone: "formal",
                                            citationStyle: "apa", styleRules: ["e-mail -> email"],
                                            personalDictionary: ["Grammar"])
        let block = context.promptBlock
        #expect(block.contains("British English"))
        #expect(block.contains("Audience: examiners"))
        #expect(block.contains("e-mail -> email"))
        #expect(block.contains("Grammar"))
        #expect(context == AdvancedPromptContext(variant: .uk, audience: "examiners", targetTone: "formal",
                                                citationStyle: "apa", styleRules: ["e-mail -> email"],
                                                personalDictionary: ["Grammar"]))
    }
}

@Suite struct OnlineRetryPolicyTests {
    @Test func statusClassification() {
        let unauthorized = ChatCompletionsClient.failure(status: 401, body: Data(), provider: .deepSeek)
        #expect(unauthorized.fatal && !unauthorized.retryable)
        let rateLimit = ChatCompletionsClient.failure(status: 429, body: Data(), provider: .deepSeek)
        #expect(!rateLimit.fatal && rateLimit.retryable)
        let server = ChatCompletionsClient.failure(status: 503, body: Data(), provider: .deepSeek)
        #expect(!server.fatal && server.retryable)
        let timeout = ChatCompletionsClient.failure(status: 408, body: Data(), provider: .deepSeek)
        #expect(!timeout.fatal && timeout.retryable)
    }

    @Test func backoffIsExponentialAndCapped() {
        #expect(ChatCompletionsClient.retryDelay(attempt: 0, base: 0.5) == 0.5)
        #expect(ChatCompletionsClient.retryDelay(attempt: 1, base: 0.5) == 1.0)
        #expect(ChatCompletionsClient.retryDelay(attempt: 2, base: 0.5) == 2.0)
        #expect(ChatCompletionsClient.retryDelay(attempt: 10, base: 0.5) == 8.0)
    }
}
