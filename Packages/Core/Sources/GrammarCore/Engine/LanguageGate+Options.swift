import Foundation

extension LanguageGate {
    /// Sentence ranges (UTF-16) of `text` a check leaves out with `options` (default: English only, other
    /// languages skipped): what `ProofreadEngine` and `CheckPipeline` skip, from the sentences' languages
    /// (`LanguageDetector.sentenceLanguages`, `CheckOptions.skips`). For `eval/language_report.py`.
    public static func foreignRanges(in text: String,
                                     options: CheckOptions = CheckOptions()) -> [NSRange] {
        let ns = text as NSString
        let blanked = blanked(text)
        let paragraphs = ParagraphSplitter.paragraphs(in: text)
        let field = LanguageDetector.fieldLanguage(paragraphs: paragraphs, sentences: { SentenceSplitter.sentences(in: ns, range: $0) },
                                                   blanked: blanked, detect: LanguageDetector.language(of:))
        return paragraphs.flatMap { p -> [NSRange] in
            let sentences = SentenceSplitter.sentences(in: ns, range: p)
            let langs = LanguageDetector.sentenceLanguages(paragraph: p, sentences: sentences, blanked: blanked,
                                                           detect: LanguageDetector.language(of:), field: { field })
            return sentences.indices.filter { options.skips(langs[$0]) }.map { sentences[$0] }
        }
    }
}
