import Foundation

/// Runs the cloud review on a field's text, one request per English paragraph and, when translation is enabled,
/// per Chinese paragraph (including one mixed with a few English words), and remembers each paragraph's answer:
/// while typing only a changed paragraph is sent again. The cache is keyed by paragraph text (and resets with a new
/// model), so moving paragraphs around costs nothing.
public actor AdvancedChecker {
    public struct Result: Sendable {
        /// Fixes in the checked text, in reading order.
        public var fixes: [AdvancedFix]
        /// The whole text's AI rate, from its rated paragraphs. Nil when nothing was long enough.
        public var aiRate: AIRate?
        /// The paragraphs this result covers (all English paragraphs that were reviewed or came from the cache).
        public var covered: [NSRange]
        /// Paragraphs whose reply was unusable (cut off, not JSON, an error).
        public var failed: Int
        /// Paragraphs sent this time (the rest came from the cache).
        public var sent: Int
    }

    struct Answer: Sendable {
        var reply: AdvancedReply
    }

    /// Cache key excludes `personalDictionary` so adding/removing a dictionary word re-filters warm replies
    /// without invalidating the entire LLM paragraph cache.
    struct CacheContext: Hashable {
        var variant: EnglishVariant
        var audience: String
        var targetTone: String?
        var citationStyle: String?
        var styleRules: [String]
        var domain: WritingDomain?
        var level: EnglishLevel?

        init(_ ctx: AdvancedPromptContext) {
            variant = ctx.variant
            audience = ctx.audience
            targetTone = ctx.targetTone
            citationStyle = ctx.citationStyle
            styleRules = ctx.styleRules
            domain = ctx.domain
            level = ctx.level
        }
    }

    struct Key: Hashable {
        var paragraph: String
        var context: CacheContext
        var identity: String
    }

    let client: any JSONCompleting
    let lanes: Int
    let enabledKinds: Set<AdvancedFixKind>
    let includeAIRate: Bool
    let identity: String
    /// The fixed prompt for this checker's enabled checks. Dynamic context is sent in the user message.
    nonisolated public let system: String
    private var cache: [Key: Answer] = [:]
    private var order: [Key] = []
    public static let cacheLimit = 400

    public init(client: any JSONCompleting, lanes: Int = 4,
                enabledKinds: Set<AdvancedFixKind> = Set(AdvancedFixKind.allCases),
                includeAIRate: Bool = true, identity: String = "") {
        self.client = client
        self.lanes = max(1, lanes)
        self.enabledKinds = enabledKinds
        self.includeAIRate = includeAIRate
        self.identity = identity
        self.system = AdvancedCheck.system(for: enabledKinds, includeAIRate: includeAIRate)
    }

    public func clearCache() {
        cache = [:]
        order = []
    }

    /// Reviews `text`. `within`: only paragraphs that touch this range (the automatic check: what's on screen).
    /// `protectBlocks`: code blocks in the text are left alone (off for a selection). Throws only what stops every
    /// request (a bad key, no balance); a bad reply for one paragraph is counted in `failed`.
    public func check(_ text: String, within: NSRange? = nil, protectBlocks: Bool = true,
                      context: AdvancedPromptContext = AdvancedPromptContext()) async throws -> Result {
        guard !enabledKinds.isEmpty || includeAIRate else {
            return Result(fixes: [], aiRate: nil, covered: [], failed: 0, sent: 0)
        }
        let ns = text as NSString
        let blocks = protectBlocks ? CodeDetector.blocks(in: text) : []
        let protected = ProtectedTokens.ranges(in: text, extra: blocks)
        let hasEnglishKinds = !enabledKinds.subtracting([.translation]).isEmpty
        struct Candidate {
            var range: NSRange
            var isEnglish: Bool
        }
        var paragraphs: [Candidate] = []
        for p in ParagraphSplitter.paragraphs(in: text) where p.length <= AdvancedCheck.maxParagraph {
            if let within, NSIntersectionRange(p, within).length == 0,
               !(within.length == 0 && within.location >= p.location && within.location <= NSMaxRange(p)) { continue }
            if ProtectedTokens.covers(protected, p) { continue }
            let paragraph = ns.substring(with: p)
            let isEnglish = AdvancedCheck.isEnglish(paragraph)
            let translates = enabledKinds.contains(.translation) && AdvancedCheck.isTranslationCandidate(paragraph)
            let hasEmbeddedChinese = enabledKinds.contains(.translation) && AdvancedCheck.containsChinese(paragraph)
            let needsRate = includeAIRate && p.length >= AdvancedCheck.minRated
            let needsEnglishReview = isEnglish && (hasEnglishKinds || needsRate || hasEmbeddedChinese)
            if needsEnglishReview || translates {
                paragraphs.append(Candidate(range: p, isEnglish: isEnglish))
            }
        }
        let cacheContext = CacheContext(context)
        var resolved: [String: Answer] = [:]
        var missing: [String] = []
        var missingSet = Set<String>()
        for p in paragraphs {
            let s = ns.substring(with: p.range)
            if let hit = cache[Key(paragraph: s, context: cacheContext, identity: identity)] {
                resolved[s] = hit
            } else if missingSet.insert(s).inserted {
                missing.append(s)
            }
        }
        var failed = 0
        var fatal: Error?
        var index = 0
        let system = self.system
        let includeAIRate = self.includeAIRate
        await withTaskGroup(of: (String, Answer?, Error?).self) { group in
            func add() {
                guard index < missing.count else { return }
                let p = missing[index]
                index += 1
                let client = self.client
                group.addTask {
                    do {
                        let user = context.promptBlock + Prompt.user(p)
                        let raw = try await client.completeJSON(user: user, system: system,
                                                                maxTokens: AdvancedCheck.maxTokens(for: p),
                                                                outputLimit: AdvancedCheck.outputLimit(for: p))
                        return (p, raw.flatMap(AdvancedReply.parse).map { Answer(reply: $0) }, nil)
                    } catch {
                        return (p, nil, error)
                    }
                }
            }
            for _ in 0..<lanes { add() }
            while let (p, answer, error) = await group.next() {
                if let e = error as? ModelFailure, e.fatal {
                    fatal = e
                    group.cancelAll()
                    break
                }
                if let answer {
                    resolved[p] = answer
                    remember(Key(paragraph: p, context: cacheContext, identity: identity), answer)
                } else {
                    failed += 1
                }
                if !Task.isCancelled { add() }
            }
        }
        if let fatal { throw fatal }
        try Task.checkCancellation()
        var fixes: [AdvancedFix] = []
        var rates: [AIRate] = []
        var covered: [NSRange] = []
        for p in paragraphs {
            let s = ns.substring(with: p.range)
            guard let answer = resolved[s] else { continue }
            covered.append(p.range)
            let local = ProtectedTokens.clip(protected, to: p.range)
            for var f in AdvancedCheck.locate(answer.reply, in: s, protected: local,
                                              protectedWords: context.personalDictionary)
            where enabledKinds.contains(f.kind) && (p.isEnglish || f.kind == .translation) {
                f.edit.range.location += p.range.location
                fixes.append(f)
            }
            if includeAIRate, p.isEnglish, var r = AdvancedCheck.rate(answer.reply, in: s) {
                r.sentences = r.sentences.map { NSRange(location: $0.location + p.range.location, length: $0.length) }
                rates.append(r)
            }
        }
        return Result(fixes: fixes, aiRate: AIRate.combined(rates), covered: covered, failed: failed,
                      sent: missing.count)
    }

    private func remember(_ key: Key, _ answer: Answer) {
        if cache[key] == nil { order.append(key) }
        cache[key] = answer
        while order.count > Self.cacheLimit {
            cache[order.removeFirst()] = nil
        }
    }
}
