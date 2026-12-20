import Foundation

/// Splits text into checkable chunks, asks the model, filters, and returns edits
/// with ranges relative to the full input text.
public struct ProofreadEngine: Sendable {
    public var client: any Corrector
    /// The check's settings. `options.variant` picks the session's system prompt; the rest are edit filters.
    public var options: CheckOptions
    /// Paragraphs longer than this (UTF-16 units) are skipped. With the output cap
    /// (`LLMClient.maxTokens`) and the ~200-token prompt this stays inside the server's 8192-token context.
    public var maxChunkLength = 3000

    public init(client: any Corrector, options: CheckOptions = CheckOptions()) {
        self.client = client
        self.options = options
    }

    public struct Result: Sendable {
        public var edits: [Edit]
        /// Paragraphs whose model reply was unusable (too different, cut off, or a server error).
        public var rejectedChunks: Int
        /// Paragraphs too long to check.
        public var skippedChunks: Int
        /// Paragraphs not sent because their language isn't checked (`CheckOptions.skips`). Such a sentence inside an
        /// English paragraph isn't counted.
        public var foreignChunks: Int = 0
    }

    /// Chunk = one paragraph (line), trimmed. Returns UTF-16 ranges relative to `text`.
    public static func chunks(of text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs]) { sub, range, _, _ in
            guard let sub, sub.rangeOfCharacter(from: .letters) != nil else { return }
            // Trim surrounding whitespace so edits don't touch indentation.
            let lead = sub.prefix(while: { $0.isWhitespace }).utf16.count
            let trail = String(sub.reversed().prefix(while: { $0.isWhitespace })).utf16.count
            out.append(NSRange(location: range.location + lead, length: range.length - lead - trail))
        }
        return out
    }

    public enum ChunkOutcome: Equatable, Sendable {
        case unchanged
        case rejected(reason: String)
        /// Edits relative to the chunk.
        case edits([Edit])
    }

    /// Everything after the model for one chunk: clean and judge the reply (`PostFilter`), diff it, and apply
    /// the settings' edit filters (`EditFilter`). `protected`: protected ranges relative to `chunk`; nil
    /// finds them in the chunk. Also used by `eval/filter` to score the settings on recorded model replies.
    public static func process(chunk: String, rawOutput: String, options: CheckOptions,
                               protected: [NSRange]? = nil) -> ChunkOutcome {
        switch PostFilter.judge(input: chunk, rawOutput: rawOutput) {
        case .unchanged:
            // High-confidence rules still run when the model returns the text unchanged. Small models miss
            // basic verb-form errors often enough that delegating these entirely to them is not reliable.
            let edits = Self.edits(chunk: chunk, corrected: chunk, options: options, protected: protected)
            return edits.isEmpty ? .unchanged : .edits(edits)
        case .rejected(let reason): return .rejected(reason: reason)
        case .corrected(let fixed):
            let edits = Self.edits(chunk: chunk, corrected: fixed, options: options, protected: protected)
            return edits.isEmpty ? .unchanged : .edits(edits)
        }
    }

    /// The part of `process` after `PostFilter.judge`: casual mode, diff, and the settings' edit filters on a
    /// corrected text the judge already accepted. `CheckPipeline` runs it on a paragraph it put together from
    /// cached sentences, so both paths filter the same way. `foreign`: ranges relative to `chunk` that aren't
    /// English (`LanguageGate`); edits that touch them are dropped whatever the settings.
    public static func edits(chunk: String, corrected fixed: String, options: CheckOptions,
                             protected: [NSRange]? = nil, foreign: [NSRange] = []) -> [Edit] {
        let ruled = GrammarRules.apply(to: fixed)
        let styled = EditFilter.keepingStyle(original: chunk, corrected: ruled)
        let target = options.casual ? EditFilter.casualText(original: chunk, corrected: styled) : styled
        let raw = Diff.edits(from: chunk, to: target).filter { !ProtectedTokens.touches($0.range, foreign) }
        guard !raw.isEmpty else { return [] }
        let prot = options.protectTokens ? (protected ?? ProtectedTokens.ranges(in: chunk)) : []
        let kept = EditFilter.apply(raw, in: chunk, options: options, protected: prot)
        return options.groupRewrites ? RewriteDetector.group(kept, in: chunk) : kept
    }

    /// `protectBlocks`: runs of code lines in the text are protected too (off for a selection).
    public func check(_ text: String, protectBlocks: Bool = true,
                      progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Result {
        let ns = text as NSString
        let ranges = Self.chunks(of: text)
        // Found on the whole text, so a fenced code block across paragraphs is seen as one.
        let blocks = options.protectTokens && protectBlocks ? CodeDetector.blocks(in: text) : []
        let protected = options.protectTokens ? ProtectedTokens.ranges(in: text, extra: blocks) : []
        let system = Prompt.system(for: options)
        let blanked = LanguageGate.blanked(text, extra: blocks)
        var known: [String: TextLanguage] = [:]
        func detect(_ s: String) -> TextLanguage {
            if let l = known[s] { return l }
            let l = LanguageDetector.language(of: s)
            known[s] = l
            return l
        }
        var field: TextLanguage?
        func fieldLanguage() -> TextLanguage {
            if let f = field { return f }
            let f = LanguageDetector.fieldLanguage(paragraphs: ranges, sentences: { CheckPipeline.sentences(in: ns, range: $0) },
                                                   blanked: blanked, detect: detect)
            field = f
            return f
        }
        var edits: [Edit] = []
        var rejected = 0, skipped = 0, foreign = 0
        for (i, p) in ranges.enumerated() {
            try Task.checkCancellation()
            progress?(i, ranges.count)
            if p.length > maxChunkLength { skipped += 1; continue }
            // A paragraph inside a code block: nothing the model may change.
            if ProtectedTokens.covers(protected, p) { continue }
            // Clearly non-English sentences never go to the model. The rest is sent as runs of English/unsure
            // sentences, one request each: what `CheckPipeline` sends with an empty cache.
            let sentences = CheckPipeline.sentences(in: ns, range: p)
            let langs = LanguageDetector.sentenceLanguages(paragraph: p, sentences: sentences, blanked: blanked,
                                                           detect: detect, field: fieldLanguage)
            let other = Set(langs.indices.filter { i in
                if options.skips(langs[i]) { return true }
                let s = ns.substring(with: sentences[i])
                return AdvancedCheck.isTranslationCandidate(s) && !AdvancedCheck.isEnglish(s)
            })
            if other.count == sentences.count { foreign += 1; continue }
            for run in LanguageDetector.runs(langs, excluded: other) {
                let r = NSUnionRange(sentences[run.lowerBound], sentences[run.upperBound])
                let chunk = ns.substring(with: r)
                var raw: String?
                do {
                    let reply = try await client.correct(chunk, system: system)
                    if reply.truncated { rejected += 1 } else { raw = reply.text }
                } catch let e as LLMClient.Failure {
                    // A bad key or an unknown model fails every paragraph: stop with the reason.
                    if e.fatal { throw e }
                    // A bad reply for one paragraph (e.g. HTTP 400) shouldn't fail the others.
                    rejected += 1
                }
                let protectedHere = ProtectedTokens.clip(protected, to: r)
                let found: [Edit]
                if let raw {
                    switch Self.process(chunk: chunk, rawOutput: raw, options: options,
                                        protected: protectedHere) {
                    case .unchanged: found = []
                    case .rejected: rejected += 1; found = []
                    case .edits(let edits): found = edits
                    }
                } else {
                    // The model failed or was cut off; still apply the deterministic backstop.
                    found = Self.edits(chunk: chunk, corrected: chunk, options: options,
                                       protected: protectedHere)
                }
                if !found.isEmpty {
                    for var e in found {
                        e.range.location += r.location
                        edits.append(e)
                    }
                }
            }
        }
        progress?(ranges.count, ranges.count)
        return Result(edits: edits, rejectedChunks: rejected, skippedChunks: skipped, foreignChunks: foreign)
    }
}

/// Deterministic, high-confidence grammar rules that run after the model, never instead of it. They are the
/// backstop for errors a small on-device model or a cloud reviewer forgets (and for a model request that fails):
/// modal/do-support auxiliaries take the base verb, not a past-tense form ("will went" → "will go").
enum GrammarRules {
    private static let pastToBase: [String: String] = [
        "went": "go", "came": "come", "saw": "see", "did": "do", "took": "take", "made": "make",
        "got": "get", "ate": "eat", "wrote": "write", "ran": "run", "spoke": "speak", "gave": "give",
        "knew": "know", "thought": "think", "brought": "bring", "bought": "buy", "began": "begin",
        "forgot": "forget", "found": "find", "left": "leave", "slept": "sleep", "told": "tell",
        "felt": "feel", "kept": "keep", "met": "meet", "sat": "sit", "stood": "stand", "won": "win",
        "lost": "lose", "paid": "pay", "said": "say", "sent": "send", "spent": "spend", "built": "build",
        "taught": "teach", "caught": "catch", "chose": "choose", "drove": "drive", "drank": "drink",
        "swam": "swim", "sang": "sing", "rang": "ring", "grew": "grow", "drew": "draw", "flew": "fly",
        "threw": "throw", "rode": "ride", "rose": "rise", "wore": "wear", "broke": "break",
        "woke": "wake", "froze": "freeze", "stole": "steal", "hid": "hide", "fell": "fall",
        "shook": "shake", "shot": "shoot", "became": "become", "understood": "understand",
    ]

    private static let auxiliaries: Set<String> = [
        "will", "would", "can", "could", "should", "may", "might", "must", "shall",
        "do", "does", "did", "don't", "doesn't", "didn't", "won't", "wouldn't", "can't", "couldn't",
        "shouldn't", "mustn't", "mightn't", "shan't",
    ]

    private static let subjects: Set<String> = ["i", "you", "he", "she", "it", "we", "they"]
    private static let determiners: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "this", "that",
    ]
    /// Adverbs that can sit between an auxiliary and a main verb ("did not went", "will never saw").
    private static let interveningAdverbs: Set<String> = [
        "not", "never", "always", "also", "even", "just", "still", "already", "probably", "really",
        "definitely", "simply", "easily", "actually", "usually", "often", "rarely", "seldom", "barely",
    ]
    private static let modalOfAuxiliaries: Set<String> = ["should", "would", "could", "must", "might"]
    private static let modalOfParticiples: Set<String> = [
        "been", "done", "gone", "had", "made", "said", "seen", "taken", "given", "known", "told", "left",
        "kept", "put", "come", "got", "gotten", "worked", "tried", "asked", "used", "called", "found",
        "thought", "bought", "brought", "sent", "written", "read", "run", "won", "lost", "paid", "built",
        "heard", "felt", "met", "shown", "changed", "started", "finished", "stopped", "helped", "waited",
        "checked", "fixed", "moved", "turned", "looked", "played", "lived", "loved", "wanted", "needed",
        "liked", "passed", "failed", "missed", "reached", "saved", "shared", "agreed", "decided", "happened",
        "become", "broken", "chosen", "driven", "eaten", "fallen", "forgotten", "spoken", "stolen", "understood",
        "tested", "noticed", "mentioned", "expected", "included", "avoided", "prevented", "created", "updated",
    ]
    /// Nouns that make the "can" or "will" after them a noun too ("the trash can fell over", "his last will left …").
    private static let nounCompounds: [String: Set<String>] = [
        "can": ["trash", "garbage", "rubbish", "soda", "beer", "tin", "watering", "spray", "paint", "oil", "gas", "petrol",
                "aerosol", "aluminium", "aluminum", "metal", "empty"],
        "will": ["free", "good", "ill", "living", "last", "political", "own", "iron"],
    ]
    /// Function words that are never valid when immediately doubled with only horizontal spaces between them.
    /// "for" is not one ("What are you looking for for dinner?").
    private static let neverDoubledWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "with", "from", "into", "between", "because", "during",
    ]
    private static let word = try! NSRegularExpression(pattern: "[A-Za-z]+(?:['’][A-Za-z]+)?")

    /// Applies only unambiguous mechanical grammar rules:
    /// 1. Modal/do-support auxiliary + (optional subject or adverb) + irregular past verb ("will went" → "will go",
    ///    "did not saw" → "did not see", "Did you went?" → "Did you go?").
    /// 2. Modal + "of" + past participle ("should of been" → "should have been", never touching "of course").
    /// 3. Immediately doubled unambiguous function words ("the the" → "the").
    /// Whitespace and every other character stay byte-for-byte as written.
    static func apply(to text: String) -> String {
        let ns = text as NSString
        struct Token {
            var text: String
            var lower: String
            var range: NSRange
        }
        let tokens = word.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m -> Token in
            let s = ns.substring(with: m.range)
            return Token(text: s, lower: s.lowercased().replacingOccurrences(of: "’", with: "'"), range: m.range)
        }
        guard tokens.count > 1 else { return text }

        func onlyWhitespace(_ a: NSRange, _ b: NSRange) -> Bool {
            guard a.location + a.length <= b.location else { return false }
            let gap = ns.substring(with: NSRange(location: a.location + a.length, length: b.location - a.location - a.length))
            return !gap.isEmpty && gap.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
        }

        func cased(_ base: String, like original: String) -> String {
            if original.count > 1, original == original.uppercased() { return base.uppercased() }
            guard let first = original.first, first.isUppercase else { return base }
            return String(first).uppercased() + base.dropFirst()
        }

        var replacements: [(NSRange, String)] = []
        func appendIfNonOverlapping(_ range: NSRange, _ value: String) {
            if let last = replacements.last, NSMaxRange(last.0) > range.location { return }
            replacements.append((range, value))
        }

        for i in tokens.indices {
            // Rule 3: Immediately doubled unambiguous function word ("the the" → "the").
            if i + 1 < tokens.count,
               tokens[i].lower == tokens[i + 1].lower,
               neverDoubledWords.contains(tokens[i].lower),
               onlyWhitespace(tokens[i].range, tokens[i + 1].range),
               // "vitamin A a day": a capital A inside a sentence is a name or a label, not the article.
               !(tokens[i].text == "A" && tokens[i + 1].text == "a" && i > 0
                   && onlyWhitespace(tokens[i - 1].range, tokens[i].range)) {
                let deleteRange = NSRange(location: NSMaxRange(tokens[i].range),
                                          length: NSMaxRange(tokens[i + 1].range) - NSMaxRange(tokens[i].range))
                appendIfNonOverlapping(deleteRange, "")
                continue
            }

            // Rule 2: "should/would/could/must/might of <past participle>" → "... have <past participle>".
            // "The might of fallen empires" is the noun.
            if modalOfAuxiliaries.contains(tokens[i].lower),
               !(tokens[i].lower == "might" && i > 0 && determiners.contains(tokens[i - 1].lower)),
               tokens.indices.contains(i + 2),
               tokens[i + 1].lower == "of",
               modalOfParticiples.contains(tokens[i + 2].lower),
               onlyWhitespace(tokens[i].range, tokens[i + 1].range),
               onlyWhitespace(tokens[i + 1].range, tokens[i + 2].range) {
                appendIfNonOverlapping(tokens[i + 1].range, cased("have", like: tokens[i + 1].text))
                continue
            }

            // Rule 1: Auxiliary + irregular past verb.
            guard auxiliaries.contains(tokens[i].lower) else { continue }
            let afterBoundary = i == 0 || !onlyWhitespace(tokens[i - 1].range, tokens[i].range)
            // "Will went home" is a person named Will, and "the will left..." uses will as a noun. Only the
            // inverted question form ("Will you went?") is unambiguous at a sentence boundary.
            if i > 0, onlyWhitespace(tokens[i - 1].range, tokens[i].range),
               determiners.contains(tokens[i - 1].lower)
                || nounCompounds[tokens[i].lower]?.contains(tokens[i - 1].lower) == true { continue }
            let capitalized = tokens[i].text.first?.isUppercase == true
            let sentenceInitial = afterBoundary && capitalized
            // Inside a sentence "Will" and "May" are a person and a month ("Then Will went home", "in May came …").
            if capitalized, !afterBoundary, ["will", "may"].contains(tokens[i].lower),
               tokens[i].text != tokens[i].text.uppercased() { continue }
            // Before a noun a participle is an adjective: "how do paid users …", "does lost data …". Right after an
            // affirmative do/does/did it is only a wrong verb form when a subject stands in front ("he did went").
            let adjectivePossible = ["do", "does", "did"].contains(tokens[i].lower)
                && !(i > 0 && onlyWhitespace(tokens[i - 1].range, tokens[i].range) && subjects.contains(tokens[i - 1].lower))
            func candidate(_ j: Int) -> Bool {
                guard tokens.indices.contains(j), let base = pastToBase[tokens[j].lower],
                      onlyWhitespace(tokens[j - 1].range, tokens[j].range) else { return false }
                // "left-handed", "found-footage": part of a compound, not a verb.
                let end = NSMaxRange(tokens[j].range)
                if end < ns.length, ns.substring(with: NSRange(location: end, length: 1)) == "-" { return false }
                // "will found a company", "will fell the tree": base verbs of their own.
                let next = tokens.indices.contains(j + 1) && onlyWhitespace(tokens[j].range, tokens[j + 1].range)
                    ? tokens[j + 1].lower : nil
                if let next, ["found", "fell"].contains(tokens[j].lower),
                   determiners.contains(next) || next == "trees" { return false }
                appendIfNonOverlapping(tokens[j].range, cased(base, like: tokens[j].text))
                return true
            }
            if !sentenceInitial, !adjectivePossible, candidate(i + 1) { continue }
            // One intervening adverb ("did not saw", "will never went") or subject pronoun ("Did you went?").
            guard tokens.indices.contains(i + 2), onlyWhitespace(tokens[i].range, tokens[i + 1].range) else { continue }
            if subjects.contains(tokens[i + 1].lower) {
                _ = candidate(i + 2)
            } else if !sentenceInitial, interveningAdverbs.contains(tokens[i + 1].lower) {
                _ = candidate(i + 2)
            }
        }
        guard !replacements.isEmpty else { return text }
        let out = NSMutableString(string: text)
        for (range, value) in replacements.reversed() { out.replaceCharacters(in: range, with: value) }
        return out as String
    }
}
