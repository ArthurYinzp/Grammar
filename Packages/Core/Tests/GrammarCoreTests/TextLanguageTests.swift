import Foundation
import Testing
@testable import GrammarCore

/// English-only language boundary and the sentence/paragraph fallbacks that keep foreign text out of the check.
/// Scored end to end by `eval/language_report.py`.
@Suite struct TextLanguageTests {
    @Test func englishBoundary() {
        #expect(LanguageDetector.language(ofChunk: "I definately need more time, its been a long week.") == .english)
        for foreign in [
            "Ich habe morgen keine Zeit, können wir das Meeting verschieben?",
            "Je pense que nous devrions en parler demain matin avec toute l'équipe.",
            "Привет, завтра утром встреча в офисе.",
        ] {
            guard case .other = LanguageDetector.language(ofChunk: foreign) else {
                Issue.record("foreign text was not skipped: \(foreign)")
                continue
            }
        }
    }

    /// Precision first: short chat is unsure, and English with foreign names is never another language.
    @Test(arguments: [
        "ok danke",
        "jo passt, bis morgen 👍",
        "Siobhan and Joaquín met Søren in São Paulo last weekend.",
        "Merci for the help yesterday, see you at the café on Friday.",
    ])
    func unsureOrEnglish(_ text: String) {
        let language = LanguageDetector.language(ofChunk: text)
        #expect(language == .english || language == .unsure)
    }

    @Test func codes() {
        #expect(TextLanguage(code: "en") == .english)
        #expect(TextLanguage(code: "unsure") == .unsure)
        #expect(TextLanguage(code: "fr") == .other("fr"))
        #expect(TextLanguage.other("fr").code == "fr")
    }

    // MARK: Filters

    private func checked(_ input: String, _ reply: String, options: CheckOptions = CheckOptions()) -> String {
        switch ProofreadEngine.process(chunk: input, rawOutput: reply, options: options) {
        case .edits(let e): return Diff.apply(e, to: input)
        default: return input
        }
    }


    @Test func slangIsKept() {
        #expect(checked("I think u should come", "I think you should come") == "I think u should come")
    }

    @Test func serialCommaRuleIsEnglishOnly() {
        let input = "We need bread, milk and eggs for the cake tonight."
        #expect(checked(input, "We need bread, milk, and eggs for the cake tonight.") == input)
    }

    @Test func styleOnlyReplyIsDropped() {
        #expect(checked("i think we should go home now", "I think we should go home now.") == "i think we should go home now")
    }

    // MARK: Text handling

    @Test func guillemetsAreQuoteStyle() {
        #expect(EditFilter.foldStyle("«va bene»") == EditFilter.foldStyle("\"va bene\""))
        let input = "Alla fine ha detto \"va bene\" e se n'è andato senza salutare."
        #expect(checked(input, "Alla fine ha detto «va bene» e se n'è andato senza salutare.") == input)
    }

    /// A decomposed accent from an app and a composed one from a reply are the same word.
    @Test func decomposedAccents() {
        let input = "I met Ana at the Cafe\u{301} near work."
        let reply = "I met Ana at the Café near work."
        let edits = Diff.edits(from: input, to: reply)
        #expect(edits.isEmpty)
        #expect(Diff.tokenize("Cafe\u{301} bar").map(\.text) == ["Cafe\u{301}", " ", "bar"])
    }

    @Test func elisions() {
        #expect(Diff.edits(from: "Bevo l'acqua dell'anno", to: "Bevo l'Acqua dell'anno").map(\.original) == ["l'acqua"])
        let e = Diff.edits(from: "Ho visto un'amico ieri", to: "Ho visto un amico ieri")
        #expect(e.count == 1)
        #expect(Diff.apply(e, to: "Ho visto un'amico ieri") == "Ho visto un amico ieri")
    }

    // MARK: Sentences, paragraphs and the field (stage 1)

    /// Labels for every sentence of `text`, as the pipeline gives them (paragraph and field fallbacks).
    private func labels(_ text: String) -> [[TextLanguage]] {
        let ns = text as NSString
        let blanked = LanguageGate.blanked(text)
        let paragraphs = ProofreadEngine.chunks(of: text)
        let field = LanguageDetector.fieldLanguage(paragraphs: paragraphs, sentences: { CheckPipeline.sentences(in: ns, range: $0) },
                                                   blanked: blanked, detect: LanguageDetector.language(of:))
        return paragraphs.map { p in
            LanguageDetector.sentenceLanguages(paragraph: p, sentences: CheckPipeline.sentences(in: ns, range: p), blanked: blanked,
                                               detect: LanguageDetector.language(of:), field: { field })
        }
    }

    @Test func mixedParagraphIsLabelledPerSentence() {
        #expect(labels("Thanks for the update on the release. Ich schicke dir die Liste morgen früh, sobald ich im Büro bin.")
            == [[.english, .other("de")]])
    }

    @Test func shortSentencesTogetherThenParagraph() {
        // Each alone too short; together German.
        #expect(labels("Danke! Bis morgen. Ich komme um acht Uhr. Alles gut bei dir?") == [[.other("de"), .other("de"), .other("de"), .other("de")]])
        // A short one next to a long Spanish sentence takes the paragraph's language.
        #expect(labels("¿Puedes enviarme el informe completo antes del viernes por la tarde? Gracias.") == [[.other("es"), .other("es")]])
    }

    @Test func shortParagraphTakesTheFieldLanguage() {
        let text = "Ik ben morgen niet op kantoor, maar ik kan wel bellen in de middag.\n\nTot straks!"
        #expect(labels(text) == [[.other("nl")], [.other("nl")]])
        // Nothing judgeable anywhere: unsure, which keeps the English filters.
        #expect(labels("ok danke\n\nbis gleich") == [[.unsure], [.unsure]])
    }

    @Test func shortEnglishStaysEnglishInAForeignField() {
        let text = "Ich habe morgen keine Zeit, können wir das verschieben? Ich melde mich später.\n\nI dont know."
        #expect(labels(text).last == [.english])
    }

    @Test func fieldLanguageIsTheMostLetters() {
        let text = "Ich habe morgen leider keine Zeit für das Meeting mit dem ganzen Team.\n\nThanks, see you there."
        let ns = text as NSString
        let f = LanguageDetector.fieldLanguage(paragraphs: ProofreadEngine.chunks(of: text),
                                               sentences: { CheckPipeline.sentences(in: ns, range: $0) },
                                               blanked: LanguageGate.blanked(text), detect: LanguageDetector.language(of:))
        #expect(f == .other("de"))
    }

    @Test func foreignSentencesSplitRuns() {
        #expect(LanguageDetector.runs([.english, .english, .other("de"), .english]) == [0...3])
        #expect(LanguageDetector.runs([.english, .other("de"), .unsure], excluded: [1]) == [0...0, 2...2])
        #expect(LanguageDetector.runs([]).isEmpty)
    }

    /// In one paragraph, the Spanish sentence is never sent (English only) while the English sentence still loses a
    /// US → UK respelling.
    @Test func pipelineSkipsTheOtherLanguageSentence() async throws {
        let english = "We should analyze the colour of the new logo before Friday."
        let spanish = "Mi nomber es Lucía y vivo en Sevilla con mi familia."
        let fake = FakeCorrector([("colour", "color"), ("nomber", "nombre")])
        let text = english + " " + spanish
        let r = try await CheckPipeline(client: fake).check(text)
        #expect(fake.calls == [english])
        #expect(Diff.apply(r.edits, to: text) == text)
        let e = try await ProofreadEngine(client: FakeCorrector([("colour", "color"), ("nomber", "nombre")])).check(text)
        #expect(e.edits == r.edits)
    }

    /// A wrong sentence split only makes smaller units; no text is ever left out.
    @Test(arguments: [
        "Wir sehen uns am 3. Oktober in Berlin, z. B. heute oder morgen.",
        "Die Wohnung Nr. 5 ist frei. Ruf mich an!",
        "¿Vienes mañana? ¡Qué bien! Te espero a las 8.",
        "Abbiamo comprato pane, latte, uova ecc. per la festa di domani.",
        "Hij woont op nr. 12, bijv. naast de bakker.",
    ])
    func sentenceSplitKeepsAllText(_ text: String) {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let s = CheckPipeline.sentences(in: ns, range: all)
        let kept = s.map { ns.substring(with: $0) }.joined().filter { !$0.isWhitespace }
        #expect(kept == text.filter { !$0.isWhitespace })
    }

    // MARK: English only

    @Test func whatIsSkipped() {
        let o = CheckOptions()
        #expect(!o.skips(.english) && !o.skips(.unsure))
        #expect(o.skips(.other("de")) && o.skips(.other("nl")) && o.skips(.other("fr")) && o.skips(.other("zh")))
    }

    /// A foreign paragraph isn't sent; the English one is.
    @Test func foreignParagraphIsSkipped() async throws {
        let fake = FakeCorrector([("We was", "We were")])
        let text = "Ich habe morgen leider keine Zeit für das Meeting mit dem Team.\n\nWe was there yesterday with the whole team."
        let r = try await CheckPipeline(client: fake, options: CheckOptions()).check(text)
        #expect(fake.calls == ["We was there yesterday with the whole team."])
        #expect(r.foreignChunks == 1)
    }
}
