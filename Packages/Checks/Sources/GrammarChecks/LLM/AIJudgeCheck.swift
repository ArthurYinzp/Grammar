import Foundation
import GrammarCore

/// The AI rate: the local signals (`AIStyleSignals`) and DeepSeek as a judge, blended. DeepSeek's API returns log
/// probabilities only for the tokens it writes, never for the user's text, so perplexity-style scores (as in
/// Binoculars) can't be computed through it: the judge reads the text and the local signal summary instead. The
/// result is a style-based estimate, not proof, and the panel says so. The judge also proposes a plainer rewrite of
/// each flagged sentence: findings of kind `aiStyle`, located by quote.
public struct AIJudgeCheck: DocumentLLMCheck {
    public let client: any JSONCompleting
    public let provider: String
    public init(client: any JSONCompleting, provider: String = "deepseek") {
        self.client = client
        self.provider = provider
    }

    public var descriptor: CheckDescriptor { Self.descriptor(.aiRate, provider: provider, output: .both) }

    /// `assistant-courtesy` is a local hint only: the judge isn't asked to look for polite phrases.
    public static let patternIDs = AIStyleSignals.patterns.map(\.id).filter { $0 != "assistant-courtesy" } + [
        "rule-of-three", "bold-lead-list", "repeated-opening", "uniform-rhythm",
        "paragraph-uniformity", "generic-content",
    ]

    public var system: String {
        "You judge whether English writing reads machine-written (by a chat model) or human-written. " + documentPreamble
            + "Before the text you get a summary of local style signals and optional domain context; treat them as a hint, "
            + "not as proof. Judge only from what you can quote.\n"
            + "Signs of machine writing, several of them together: inflated significance (\"plays a pivotal role\", \"a testament "
            + "to\"); a comment tacked on with -ing (\", highlighting the need for\"); vague authority (\"experts agree\") with no "
            + "source; contrast framing (\"not just X but Y\", \"should be seen as X rather than Y\"); the formula \"Despite these "
            + "challenges\"; lists of exactly three, again and again; \"serves as\", \"stands as\" or \"boasts\" where \"is\" or \"has\" "
            + "would do; dense noun phrases built from abstract nouns; a high density of stock words (underscore, emphasize, "
            + "crucial, comprehensive, enhance, insights); bold-lead bullet templates; the same sentence and paragraph rhythm "
            + "throughout; general statements that would fit any text on the topic; chat leftovers and unfilled placeholders.\n"
            + "Signs of a human writer: details only this writer would know (a named person, place, time or event), an uneven or "
            + "personal voice, an odd but apt word, an opinion with its own reason, digressions, loose ends.\n"
            + "NEVER count as signs of machine writing: simple grammar or vocabulary, repetition, short sentences, learner errors and "
            + "unidiomatic phrasing (which non-native human writers produce), correct grammar, formal or academic register, "
            + "citations, technical terms, em dashes, curly quotes, one stock word such as \"delve\", or \"In conclusion\". People "
            + "learn these phrases too: when the evidence is weak, mixed or fits an ordinary essay, score below 30.\n"
            + "Keys: \"score\" (0 to 100, how strong the signs of machine writing are), \"confidence\" (0 to 1), \"reason\" "
            + "(at most 25 words), \"human\": up to 4 exact quotes that show a human writer, \"sentences\": up to 8 objects "
            + "{\"quote\" (an exact sentence from the text), "
            + "\"risk\" (0 to 100, how strongly this sentence reads machine-written), "
            + "\"patterns\" (ids from: " + Self.patternIDs.joined(separator: ", ") + "), \"rewrite\" (the sentence "
            + "rewritten to read naturally human, same meaning, same facts)}. Only sentences that read machine-written. A score "
            + "without exact quotes in \"sentences\" is ignored."
    }

    /// A text too short for a rate isn't sent: the answer couldn't be used.
    public func run(_ input: CheckInput) async throws -> CheckOutput {
        guard AIRateScale.isLongEnough(input.text) else { return CheckOutput() }
        return try await ask(input, maxTokens: min(8192, input.text.utf16.count + 1500),
                             outputLimit: input.text.utf16.count * 4 + 8000)
    }

    public func user(_ input: CheckInput) -> String {
        let domain = input.context.domain ?? WritingDomain.detect(bundleID: nil, text: input.text)
        let local = AIStyleSignals.analyse(input.text, domain: domain)
        let domainLine = domain != .general ? "Domain: \(domain.rawValue)\n" : ""
        let level = input.context.level.map { "For the rewrites only:\n\($0.promptLines)\n" } ?? ""
        return "Local signals: \(local.summary)\n" + domainLine + level + Prompt.user(input.text)
    }

    private static func localDetail(_ local: AIStyleSignals.Report) -> String {
        let kinds = AIStyleSignals.Kind.allCases
            .filter { (local.kindScores[$0] ?? 0) > 0 }
            .map { "\($0.title) \(local.kindScores[$0] ?? 0)" }
        let parts = kinds + local.reasons
        return parts.isEmpty ? String(localized: "No strong local AI patterns detected.") : parts.joined(separator: " · ")
    }

    /// How much the judge counts against the local signals: 0.5 at no confidence, 0.8 at full.
    public static func blend(local: Int, judge: Int, confidence: Double) -> Int {
        let w = 0.5 + 0.3 * min(1, max(0, confidence))
        return Int(min(100, max(0, w * Double(judge) + (1 - w) * Double(local))).rounded())
    }

    /// Calibrated blend of local stylometric signals and an LLM judge's score:
    /// - Protects clean human writing when local signals are silent and judge confidence is modest (anti-hallucination);
    /// - Shrinks borderline scores on very short passages (< 60 words) unless explicit chatbot residue is present;
    /// - Accounts for legitimate academic register when `domain == .academic`;
    /// - Never reaches “strong” on the judge's word alone (`AIRateScale.capped`);
    /// - Enforces a high floor when unmistakable chatbot leftovers (`placeholder`, `chatbot-residue`, `cutoff-disclaimer`) appear.
    public static func calibratedBlend(local: AIStyleSignals.Report, judge: Int, confidence: Double,
                                       domain: WritingDomain? = nil) -> Int {
        let c = min(1, max(0, confidence))
        let clampedJudge = min(100, max(0, judge))
        let hasResidue = local.kinds.contains(.residue)

        var score: Double
        if !hasResidue, local.score < 12, local.kinds.isEmpty, clampedJudge >= 45, c < 0.85 {
            // No local fingerprints across all 4 families: dampen an unsupported LLM judge spike.
            let w = 0.28 + 0.22 * c
            score = w * Double(clampedJudge) + (1 - w) * Double(local.score)
        } else {
            let w = 0.5 + 0.3 * c
            score = w * Double(clampedJudge) + (1 - w) * Double(local.score)
        }

        if !hasResidue, local.words > 0, local.words < 60, c < 0.9 {
            score *= 0.65 + 0.35 * (Double(local.words) / 60.0)
        }
        if domain == .academic, !hasResidue, local.kinds.isSubset(of: [.rhetorical]), clampedJudge < 85 {
            score = max(0, score - 10.0)
        }
        if hasResidue {
            score = max(score, Double(max(local.score, 65)))
        }
        return AIRateScale.capped(Int(min(100, max(0, score)).rounded()), local: local)
    }

    /// Resolves per-sentence AI risk directly from the LLM judge's explicit risk score (or inferred from the
    /// document judge score when omitted), keeping only unmistakable local chat-residue floors.
    public static func calibratedSentenceRisk(local: AIStyleSignals.SentenceAssessment?,
                                              judgeRisk: Int?,
                                              documentJudge: Int,
                                              confidence: Double,
                                              patternCount: Int) -> Int {
        if let local, local.families.contains(.residue) {
            return max(80, local.score)
        }
        if let explicit = judgeRisk {
            return min(100, max(0, explicit))
        }
        let base = Double(min(100, max(0, documentJudge))) * 0.82 + Double(min(3, patternCount)) * 6.0
        let localFloor = Double(local?.score ?? 0) * 0.85
        return Int(min(100, max(45, max(base, localFloor))).rounded())
    }

    public func parse(_ json: [String: Any], input: CheckInput) -> CheckOutput {
        let domain = input.context.domain ?? WritingDomain.detect(bundleID: nil, text: input.text)
        let local = AIStyleSignals.analyse(input.text, domain: domain)
        let ns = input.text as NSString
        guard local.words >= AIRateScale.minWords, let claimed = LLMJSON.number(json["score"]) else { return CheckOutput() }
        let quoted = (json["sentences"] as? [[String: Any]] ?? []).contains {
            ($0["quote"] as? String).map { QuoteLocator.uniqueRange(of: $0, in: ns) != nil } ?? false
        }
        let confidence = min(1, max(0, LLMJSON.number(json["confidence"]) ?? 0.5))
        let judgeScore = AIRateScale.supported(Int(min(100, max(0, claimed)).rounded()), quoted: quoted, local: local)
        let score = Self.calibratedBlend(local: local, judge: judgeScore, confidence: confidence, domain: domain)
        var highlights: [Insight.Highlight] = []
        var findings: [Finding] = []
        let protected = input.protected
        let dictWords = input.context.personalDictionary.words.sorted()
        for s in (json["sentences"] as? [[String: Any]] ?? []).prefix(8) {
            guard let q = s["quote"] as? String, let r = QuoteLocator.uniqueRange(of: q, in: ns) else { continue }
            let patterns = LLMJSON.strings(s["patterns"]).filter { Self.patternIDs.contains($0) }
            let localAssessment = local.assessment(for: r)
            let explicitRisk = LLMJSON.number(s["risk"]).map { Int(min(100, max(0, $0)).rounded()) }
            let sentenceScore = Self.calibratedSentenceRisk(
                local: localAssessment,
                judgeRisk: explicitRisk,
                documentJudge: judgeScore,
                confidence: confidence,
                patternCount: patterns.count)
            let surfacedScore = max(35, sentenceScore)
            let level = AIStyleSignals.SentenceRiskLevel.from(score: surfacedScore)
            highlights.append(.init(range: r, kind: level.highlightKind,
                                    note: patterns.joined(separator: ", "),
                                    score: surfacedScore))
            if let rewrite = (s["rewrite"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rewrite.isEmpty,
               rewrite != ns.substring(with: r) {
                let candidate = Edit(range: r, original: ns.substring(with: r), replacement: rewrite)
                let validation = SuggestionValidator.validate(
                    candidate, category: .aiStyle, in: input.text,
                    protected: protected,
                    protectedWords: dictWords)
                if let verified = validation.edit,
                   !findings.contains(where: { $0.edit.overlaps(verified) }) {
                    findings.append(Finding(edit: verified,
                                            category: .aiStyle, reason: String(localized: "Reads less machine-written."),
                                            check: .aiRate, ruleID: "ai-judge:rewrite",
                                            confidence: max(0.55, confidence * 0.8), canAutoApply: false))
                }
            }
        }
        // If the judge omitted sentences, fall back to locally risky sentences; otherwise still surface
        // unmistakable chatbot leftovers (.residue) if the judge missed them.
        let judgeReturnedSentences = !highlights.isEmpty
        for assessment in local.riskySentences {
            let overlaps = highlights.contains { NSIntersectionRange($0.range, assessment.range).length > 0 }
            if overlaps { continue }
            let hasResidue = assessment.families.contains(.residue)
            if !judgeReturnedSentences || hasResidue {
                highlights.append(.init(range: assessment.range,
                                        kind: assessment.level.highlightKind,
                                        note: assessment.patternIDs.joined(separator: ", "),
                                        score: assessment.score))
            }
        }
        let scores: [Insight.Score] = [
            .init(id: "ai-rate", name: String(localized: "AI rate"), value: Double(score),
                  detail: AIRateScale.detail(score, words: local.words), about: AIRateScale.about, lowerIsBetter: true),
            .init(id: "ai-local", name: String(localized: "Local style signals"), value: Double(local.score),
                  detail: Self.localDetail(local),
                  lowerIsBetter: true),
            .init(id: "ai-judge",
                  name: String(localized: "DeepSeek judgement"),
                  value: Double(judgeScore),
                  detail: String(localized: "Confidence \(Int((confidence * 100).rounded()))%"), lowerIsBetter: true),
        ]
        let human = LLMJSON.strings(json["human"]).filter { QuoteLocator.uniqueRange(of: $0, in: ns) != nil }.prefix(3)
        let insight = Insight(
            check: .aiRate,
            scores: scores,
            highlights: highlights.sorted { $0.range.location < $1.range.location },
            items: [(json["reason"] as? String) ?? "",
                    human.isEmpty ? "" : String(localized: "Reads human:") + " " + human.map { "“\($0)”" }.joined(separator: " "),
                    local.summary].filter { !$0.isEmpty })
        return CheckOutput(findings: findings.sorted { $0.edit.range.location < $1.edit.range.location }, insights: [insight])
    }
}
