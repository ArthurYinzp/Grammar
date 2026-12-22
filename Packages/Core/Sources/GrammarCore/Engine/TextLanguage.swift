import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Whether one piece of text is English, clearly another language, or too short/ambiguous to judge.
/// Grammar checks English only: `.other` is skipped and never reaches the model.
public enum TextLanguage: Hashable, Sendable {
    case english
    /// The recognizer has a confident non-English label (kept only for diagnostics).
    case other(String)
    /// Too short, mixed, or the recognizer isn't sure.
    case unsure

    /// From a code: "en" is English; "unsure" or an empty code is `.unsure`; anything else `.other`.
    public init(code: String) {
        switch code.lowercased() {
        case "en": self = .english
        case "", "unsure": self = .unsure
        default: self = .other(code.lowercased())
        }
    }

    public var code: String {
        switch self {
        case .english: return "en"
        case .other(let c): return c
        case .unsure: return "unsure"
        }
    }

}
/// Decides whether text is English, clearly non-English, or too ambiguous to judge. Precision comes first:
/// English with typos or names must never be skipped. Uses `NLLanguageRecognizer` on-device; pass text with
/// code and links blanked out (`LanguageGate.blanked(_:)`).
///
/// - Fewer than `LanguageGate.minLetters` letters: unsure (short chat fools the recognizer).
/// - Two distinct English function words (`LanguageGate.englishMarkers`): English, whatever the recognizer says.
/// - English as the recognizer's top guess at `minConfidence`: English.
/// - A confident non-English result meeting `LanguageGate.foreignLanguage`: `.other`.
/// - Anything else: unsure.
///
/// In a field, language is decided per run of sentences (`sentenceLanguages`): long sentences alone, short ones
/// together, then the paragraph, then the field's main language (`fieldLanguage`).
public enum LanguageDetector {
    public static let minConfidence = 0.90
    public static let maxEnglish = 0.005

    public static func language(of text: String) -> TextLanguage {
        guard LanguageGate.judgeable(text) else { return .unsure }
        if LanguageGate.hasEnglishMarkers(text) { return .english }
        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 10)
        guard let top = guesses.max(by: { $0.value < $1.value }) else { return .unsure }
        if top.key == .english { return top.value >= minConfidence ? .english : .unsure }
        if LanguageGate.englishMarkerCount(text, upTo: 1) > 0 { return .unsure }
        guard top.value >= LanguageGate.minConfidence, (guesses[.english] ?? 0) <= maxEnglish else { return .unsure }
        return TextLanguage.other(top.key.rawValue)
        #else
        return .unsure
        #endif
    }

    /// The recognizer's best guess for `text` and its probability, however short the text (no letter minimum, no
    /// other rule): for words inside an edit (`EditFilter.leaksLanguage`).
    public static func topGuess(_ text: String) -> (TextLanguage, Double)? {
        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let top = recognizer.languageHypotheses(withMaximum: 1).first else { return nil }
        return (TextLanguage(code: top.key.rawValue), top.value)
        #else
        return nil
        #endif
    }

    /// The language of `text` after code, links and identifiers are blanked out (`LanguageGate.blanked`).
    /// `protected`: extra ranges to blank, relative to `text` (code blocks found on the whole field).
    public static func language(ofChunk text: String, protected: [NSRange] = []) -> TextLanguage {
        language(of: LanguageGate.blanked(text, extra: protected) as String)
    }

    // MARK: Sentences, paragraphs, field (languages/PLAN §2.2)

    /// The language of each sentence of one paragraph. `blanked`: the whole text through `LanguageGate.blanked`;
    /// `sentences`: the paragraph's sentence ranges in it (`CheckPipeline.sentences`); `detect` labels one blanked
    /// text (the pipeline passes a cached `language(of:)`); `field` gives the field's language, asked only when
    /// needed.
    ///
    /// 1. A sentence long enough to judge (`LanguageGate.judgeable`) is judged on its own.
    /// 2. The short ones are judged together; when even together too short, they are English if they lean English
    ///    (`LanguageGate.leansEnglish`: an English function word, or English as the recognizer's best guess).
    /// 3. A sentence still unsure takes the paragraph's language; a paragraph that is too short or unsure takes the
    ///    field's (`fieldLanguage`). Nothing judgeable anywhere: unsure, which runs today's (English) filters.
    public static func sentenceLanguages(paragraph: NSRange, sentences: [NSRange], blanked: NSString,
                                         detect: (String) -> TextLanguage, field: () -> TextLanguage,
                                         leansEnglish: (String) -> Bool = LanguageGate.leansEnglish) -> [TextLanguage] {
        var out = [TextLanguage](repeating: .unsure, count: sentences.count)
        var short: [Int] = []
        for (i, r) in sentences.enumerated() {
            let s = blanked.substring(with: r)
            if LanguageGate.judgeable(s) { out[i] = detect(s) } else { short.append(i) }
        }
        if !short.isEmpty {
            let together = short.map { blanked.substring(with: sentences[$0]) }.joined(separator: " ")
            if LanguageGate.judgeable(together) {
                let l = detect(together)
                for i in short { out[i] = l }
            } else if leansEnglish(together) {
                // Too short to judge but leaning English ("I dont know." in a foreign field): English, as the
                // language gate keeps it, so English never loses its filters to a neighbour.
                for i in short { out[i] = .english }
            }
        }
        guard out.contains(.unsure) else { return out }
        var paragraphLanguage = sentences.count > 1 ? detect(blanked.substring(with: paragraph)) : out[0]
        if paragraphLanguage == .unsure { paragraphLanguage = field() }
        return out.map { $0 == .unsure ? paragraphLanguage : $0 }
    }

    /// The language most of the field's judged text is in, by letters: every sentence long enough to judge, in
    /// every paragraph. Unsure when none is labelled.
    public static func fieldLanguage(paragraphs: [NSRange], sentences: (NSRange) -> [NSRange], blanked: NSString,
                                     detect: (String) -> TextLanguage) -> TextLanguage {
        var letters: [TextLanguage: Int] = [:]
        for p in paragraphs {
            for r in sentences(p) {
                let s = blanked.substring(with: r)
                guard LanguageGate.judgeable(s) else { continue }
                let l = detect(s)
                guard l != .unsure else { continue }
                letters[l, default: 0] += s.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            }
        }
        return letters.max { ($0.value, $1.key.code) < ($1.value, $0.key.code) }?.key ?? .unsure
    }

    /// Runs of neighbouring sentences that are not excluded: clearly foreign sentences split the request, while
    /// English and unsure sentences stay together because they use the same English prompt and filters.
    public static func runs(_ languages: [TextLanguage], excluded: Set<Int> = []) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        for i in languages.indices where !excluded.contains(i) {
            if let last = out.last, last.upperBound == i - 1 {
                out[out.count - 1] = last.lowerBound...i
            } else {
                out.append(i...i)
            }
        }
        return out
    }
}

/// Script-level English and Chinese/CJK classification helpers shared by `Engine/` (`ProofreadEngine`,
/// `CheckPipeline`, `SentenceSplitter`, `CheckScheduler`) and `Review/` (`AdvancedCheck`, `SuggestionValidator`).
/// Living here keeps `Engine/` free of reverse dependencies on `Review/AdvancedCheck`.
public enum ScriptChecks {
    /// Fewer Latin letters than this: too little English to review or rate.
    public static let minEnglishLetters = 12

    /// Han ideographs and the CJK punctuation written with them.
    public static func isChinese(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,
             0x3000...0x303F, 0xFF00...0xFF0F, 0xFF1A...0xFF20:
            return true
        default:
            return false
        }
    }

    /// The text holds Han characters or CJK punctuation.
    public static func containsChinese(_ s: String) -> Bool { s.unicodeScalars.contains(where: isChinese) }

    /// The text holds Han ideographs (not only Chinese punctuation).
    public static func containsHan(_ s: String) -> Bool { s.unicodeScalars.contains(where: isHan) }

    private static func isHan(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    /// A paragraph to send for translation even when it is mostly or entirely Chinese. A few English words inside
    /// the Chinese do not disqualify it: the model receives the whole paragraph so it can read the full sentence.
    /// Japanese or Korean text that happens to contain Han characters is not treated as Chinese.
    public static func isTranslationCandidate(_ paragraph: String) -> Bool {
        guard containsHan(paragraph), !containsKanaOrHangul(paragraph) else { return false }
        switch LanguageDetector.language(ofChunk: paragraph) {
        case .english, .unsure:
            return true
        case .other(let code):
            return code.lowercased().hasPrefix("zh")
        }
    }

    private static func containsKanaOrHangul(_ s: String) -> Bool {
        s.unicodeScalars.contains { u in
            switch u.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0x1100...0x11FF, 0x3130...0x318F,
                 0xAC00...0xD7AF, 0xD7B0...0xD7FF:
                return true
            default:
                return false
            }
        }
    }

    /// The paragraph is English enough to review: with its Chinese left out, enough Latin letters, and the detector
    /// doesn't put it in another language.
    public static func isEnglish(_ paragraph: String, minLetters: Int = minEnglishLetters) -> Bool {
        let latin = String(String.UnicodeScalarView(paragraph.unicodeScalars.map { isChinese($0) ? " " : $0 }))
        guard latin.unicodeScalars.filter({ $0.properties.isAlphabetic && $0.value < 0x250 }).count >= minLetters
        else { return false }
        switch LanguageDetector.language(ofChunk: latin) {
        case .english, .unsure: return true
        default: return false
        }
    }
}
