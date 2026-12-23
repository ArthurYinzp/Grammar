import Foundation
import GrammarCore
import NaturalLanguage

/// Readability, offline: Flesch reading ease and grade, long sentences, passive voice (NLTagger), and words repeated
/// in one paragraph. The wordy-phrase replacements are the editable `plain-language` skill.
public struct ReadabilityCheck: Check {
    public init() {}

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .readability, output: .insight, scope: .document, trigger: .asYouType, engine: .rules,
                        privacy: .staysOnMac, priority: 5)
    }

    /// A sentence longer than this (words) is hard to read.
    public static let longSentence = 30
    /// A content word used this often in one paragraph is repetitive.
    public static let repeatedUses = 3

    static let beForms: Set<String> = ["is", "are", "was", "were", "be", "been", "being", "am", "get", "got",
                                       "gets", "getting"]
    static let irregularParticiples: Set<String> = [
        "known", "given", "taken", "shown", "seen", "done", "made", "written", "found", "held", "built", "brought",
        "thought", "told", "sold", "paid", "sent", "spent", "left", "kept", "led", "met", "put", "set", "read", "run",
        "begun", "chosen", "driven", "eaten", "fallen", "forgotten", "frozen", "hidden", "spoken", "stolen", "torn",
        "worn", "drawn", "grown", "thrown", "understood", "taught", "caught", "bought", "won", "hit", "cut", "felt",
    ]
    /// Adjectives in the shape of a participle: “she is interested” is not passive.
    static let adjectives: Set<String> = [
        "interested", "excited", "tired", "worried", "pleased", "bored", "married", "scared", "confused", "surprised",
        "disappointed", "concerned", "satisfied", "supposed", "experienced", "qualified", "talented", "gifted", "left",
        "need", "indeed", "red", "limited", "complicated", "dedicated", "motivated", "determined", "used",
    ]
    static let stopwords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "of", "to", "in", "on", "at", "for", "with", "by", "from", "as", "is",
        "are", "was", "were", "be", "been", "it", "its", "this", "that", "these", "those", "which", "who", "whom",
        "not", "no", "can", "will", "would", "should", "could", "may", "might", "has", "have", "had", "their",
        "they", "them", "there", "than", "then", "also", "more", "most", "such", "into", "about", "what", "when",
        "where", "while", "our", "your", "his", "her", "she", "he", "we", "you", "i", "my", "do", "does", "did",
    ]

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let report = input.insights ? Self.analyse(input.text) : Report()
        return CheckOutput(insights: report.words > 0 ? [report.insight] : [])
    }

    public struct Report: Equatable, Sendable {
        public var words = 0
        public var sentences = 0
        public var syllables = 0
        public var longSentences: [NSRange] = []
        public var passive: [NSRange] = []
        public var repeated: [NSRange] = []

        /// Flesch reading ease, 0…100 (higher is easier).
        public var fleschEase: Double {
            guard words > 0, sentences > 0 else { return 0 }
            let v = 206.835 - 1.015 * Double(words) / Double(sentences) - 84.6 * Double(syllables) / Double(words)
            return min(100, max(0, v))
        }

        /// Flesch–Kincaid grade level.
        public var grade: Double {
            guard words > 0, sentences > 0 else { return 0 }
            return max(0, 0.39 * Double(words) / Double(sentences) + 11.8 * Double(syllables) / Double(words) - 15.59)
        }

        /// 100 with no long sentence, 0 when half the sentences or more are long.
        public var clarity: Double {
            sentences == 0 ? 100 : max(0, 100 - Double(longSentences.count) / Double(sentences) * 200).rounded()
        }

        public var insight: Insight {
            Insight(check: .readability,
                    scores: [.init(id: "readability", name: String(localized: "Readability"), value: fleschEase.rounded(),
                                   detail: String(localized: "Flesch reading ease \(Int(fleschEase.rounded())) · grade \(String(format: "%.1f", grade)) · \(words) words, \(sentences) sentences")),
                             .init(id: "clarity", name: String(localized: "Clarity"), value: clarity,
                                   detail: String(localized: "\(longSentences.count) long sentence(s), \(passive.count) passive")),
                    ],
                    highlights: longSentences.map { .init(range: $0, kind: "long", note: String(localized: "Long sentence: consider splitting it.")) }
                        + passive.map { .init(range: $0, kind: "passive", note: String(localized: "Passive voice: consider the active voice.")) }
                        + repeated.map { .init(range: $0, kind: "repeated", note: String(localized: "This word is used often in the paragraph.")) })
        }
    }

    public static func analyse(_ text: String) -> Report {
        var r = Report()
        let ns = text as NSString
        for s in TextUnits.sentences(in: text) {
            let words = TextUnits.words(in: ns.substring(with: s))
            guard !words.isEmpty else { continue }
            r.sentences += 1
            r.words += words.count
            let sentence = ns.substring(with: s) as NSString
            r.syllables += words.reduce(0) { $0 + TextUnits.syllables(sentence.substring(with: $1)) }
            if words.count > longSentence { r.longSentences.append(s) }
        }
        r.passive = passiveVoice(in: text)
        for p in Paragraphs.ranges(in: text) { r.repeated += repeatedWords(in: ns.substring(with: p), offset: p.location) }
        return r
    }

    /// "is/was/were/been … + past participle", with at most one adverb between (NLTagger tags the participle a verb).
    public static func passiveVoice(in text: String) -> [NSRange] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        var tokens: [(range: NSRange, word: String, tag: NLTag?)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, r in
            tokens.append((NSRange(r, in: text), String(text[r]).lowercased(), tag))
            return true
        }
        var out: [NSRange] = []
        var i = 0
        while i < tokens.count {
            if beForms.contains(tokens[i].word) {
                var j = i + 1
                if j < tokens.count, tokens[j].tag == .adverb { j += 1 }
                if j < tokens.count, tokens[j].tag == .verb, isParticiple(tokens[j].word) {
                    out.append(NSUnionRange(tokens[i].range, tokens[j].range))
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return out
    }

    static func isParticiple(_ w: String) -> Bool {
        !adjectives.contains(w) && ((w.hasSuffix("ed") && w.count > 3) || irregularParticiples.contains(w))
    }

    /// Later uses of a content word (4+ letters, not a stopword) used `repeatedUses` times or more.
    static func repeatedWords(in paragraph: String, offset: Int) -> [NSRange] {
        let ns = paragraph as NSString
        var seen: [String: [NSRange]] = [:]
        for w in TextUnits.words(in: paragraph) {
            let word = ns.substring(with: w).lowercased()
            guard word.count >= 4, !stopwords.contains(word), word.allSatisfy(\.isLetter) else { continue }
            seen[word, default: []].append(w)
        }
        return seen.values.filter { $0.count >= repeatedUses }.flatMap { $0.dropFirst() }
            .map { NSRange(location: $0.location + offset, length: $0.length) }
            .sorted { $0.location < $1.location }
    }
}
