import Foundation

/// The base check of a text with a model: what is sent, in which order, and what comes back as edits. A sentence cache
/// keeps checking as you type cheap: after a typing pause only the sentences that changed go to the model.
///
/// - The request unit is a run of sentences next to each other that aren't in the cache. With an empty
///   cache that's the whole paragraph. After an edit inside one sentence, only that sentence is sent.
/// - The cache maps sentence text (plus the English variant, which picks the prompt) to the model's
///   corrected text after `PostFilter.judge`. The settings' edit filters (`EditFilter`: level, casual,
///   protect) run on every check, so changing them needs no new request.
/// - A fix that crosses a sentence boundary ("home. and" → "home, and") is cached for the sentences it
///   joins, as one unit.
/// - The cursor's paragraph goes first, then the others by distance from the cursor; `Scope.visible`
///   and `Scope.maxLength` limit what one pass looks at.
/// - Text that isn't English (`CheckOptions.skips`) is never sent: such a paragraph is skipped, and such a
///   sentence inside another paragraph splits the request around it.
///
/// One pipeline per model: `setClient(_:)` clears the cache. The cache holds the user's text in memory
/// only; it is never written anywhere.
public actor CheckPipeline {
    public private(set) var client: any Corrector
    public private(set) var options: CheckOptions
    /// Paragraphs longer than this (UTF-16 units) are skipped. With the output cap (`LLMClient.maxTokens`) and the
    /// ~200-token prompt this stays inside an 8192-token context.
    public var maxChunkLength = 3000
    /// Most sentence results kept; the least recently used quarter goes when it's full.
    public var cacheCapacity = 4000
    /// How long a rejected sentence reply stays suppressed before the pipeline retries it.
    public var rejectionTTL: TimeInterval = 300
    /// Monotonic-friendly clock seam for tests.
    var now: () -> Date = { Date() }
    /// Longest run of sentences looked up as one cached unit (a fix that joined sentences).
    static let maxUnitSentences = 8
    /// Most model requests in flight at once (Optimization A3). With more than one, the requests of the next
    /// paragraphs in check order start while the current one is awaited; results are still used in check order,
    /// so the edits and partial updates are the same as one at a time.
    public private(set) var maxConcurrentRequests = 1
    /// Worst-case token budget across concurrent in-flight requests (`tokenCost`). A single request always runs.
    public private(set) var tokenBudget = 8192


    private var cache = Cache()
    /// Blanked sentence or paragraph text → English, foreign or unsure. Same cost as the gate's recognizer call.
    private var detectedCache: [String: TextLanguage] = [:]
    /// Short blanked text → leans English (`LanguageGate.leansEnglish`, one recognizer call).
    private var leansCache: [String: Bool] = [:]

    public init(client: any Corrector, options: CheckOptions = CheckOptions()) {
        self.client = client
        self.options = options
    }

    /// New settings for the next check. Only the English variant changes the prompt (and the cache key).
    public func setOptions(_ options: CheckOptions) { self.options = options }

    public func setMaxConcurrentRequests(_ n: Int, tokenBudget: Int = 8192) {
        maxConcurrentRequests = max(1, n)
        self.tokenBudget = tokenBudget
    }

    /// A different model (or provider): its answers differ, so the cache starts empty. `sameModel`: the same
    /// model through a new client (a new API key, a restarted server): the cache stays.
    public func setClient(_ client: any Corrector, sameModel: Bool = false) {
        self.client = client
        if !sameModel { cache.removeAll() }
    }

    public func clearCache() {
        cache.removeAll()
        detectedCache.removeAll()
        leansCache.removeAll()
    }

    /// Tests: puts a correction for `text` (one sentence or a unit) straight into the cache.
    func seed(_ text: String, _ corrected: String, prompt: PromptChoice = PromptChoice()) {
        cache.set(Cache.Key(prompt: prompt, text: text), .corrected(corrected), capacity: cacheCapacity, now: now())
    }

    /// The language of one blanked text (`LanguageDetector.language(of:)`), cached.
    private func detect(_ blanked: String) -> TextLanguage {
        if let known = detectedCache[blanked] { return known }
        let found = LanguageDetector.language(of: blanked)
        if detectedCache.count >= cacheCapacity { detectedCache.removeAll() }
        detectedCache[blanked] = found
        return found
    }

    private func leansEnglish(_ blanked: String) -> Bool {
        if let known = leansCache[blanked] { return known }
        let found = LanguageGate.leansEnglish(blanked)
        if leansCache.count >= cacheCapacity { leansCache.removeAll() }
        leansCache[blanked] = found
        return found
    }

    public typealias Scope = CheckScope
    public typealias Result = CheckResult

    /// Sentence results in the cache (for tests and the debug menu).
    public var cachedCount: Int { cache.count }

    /// Checks `text`. `control` lets a `CheckScheduler` stop the pass between requests (it throws
    /// `CancellationError` then). `partial` gets the edits found so far after each paragraph.
    /// Optional `options` and `client` apply atomically to this pass without cross-await mutation races.
    public func check(_ text: String, scope: Scope = Scope(), options overrideOptions: CheckOptions? = nil,
                      client overrideClient: (any Corrector)? = nil, control: PassControl? = nil,
                      partial: (@Sendable (Result) -> Void)? = nil) async throws -> Result {
        // Settings for the whole pass, even if they change while it waits on the model.
        let pass = CheckPass(text, options: overrideOptions ?? options, client: overrideClient ?? client, scope: scope,
                             control: control, lanes: maxConcurrentRequests, tokenBudget: tokenBudget)
        defer { pass.ahead.cancelAll() }
        for position in pass.selected.indices {
            let p = pass.selected[position], paragraph = pass.paragraphs[p]
            if paragraph.length > maxChunkLength {
                pass.skipped += 1
            } else if ProtectedTokens.covers(pass.protected, paragraph) {
                // A paragraph inside a code block: nothing the model may change.
                pass.protectedChunks += 1
            } else if let plan = plan(p, in: pass) {
                let failed = try await request(p, plan, at: position, in: pass)
                collectEdits(p, plan, failed: failed, in: pass)
                // Only mark a paragraph covered when no sentence request failed transiently; otherwise a transient
                // error would wipe previously valid pending fixes in this paragraph during `FixList.reconcile`.
                if failed.isEmpty { pass.covered.append(paragraph) }
                partial?(pass.result(complete: false))
                continue
            } else {
                pass.foreignChunks += 1
            }
            pass.covered.append(paragraph)
        }
        return pass.result(complete: true)
    }

    // MARK: One pass

    /// What paragraph `p` sends to the model; nil when it sends nothing: too long, code, not English.
    private func plan(_ p: Int, in pass: CheckPass) -> CheckPass.Plan? {
        if let known = pass.plans[p] { return known }
        let plan = makePlan(pass.paragraphs[p], in: pass)
        pass.plans[p] = .some(plan)
        return plan
    }

    private func makePlan(_ paragraph: NSRange, in pass: CheckPass) -> CheckPass.Plan? {
        guard paragraph.length <= maxChunkLength, !ProtectedTokens.covers(pass.protected, paragraph) else { return nil }
        let sentences = SentenceSplitter.sentences(in: pass.ns, range: paragraph)
        let languages = LanguageDetector.sentenceLanguages(
            paragraph: paragraph, sentences: sentences, blanked: pass.blanked, detect: { detect($0) },
            field: { fieldLanguage(in: pass) }, leansEnglish: { leansEnglish($0) })
        // Clearly non-English sentences — and pure/mostly-Chinese translation-only sentences that have no
        // English to proofread — are never sent to the base English corrector and get no local edits.
        let foreign = Set(languages.indices.filter { i in
            if pass.options.skips(languages[i]) { return true }
            let s = pass.ns.substring(with: sentences[i])
            return ScriptChecks.isTranslationCandidate(s) && !ScriptChecks.isEnglish(s)
        })
        return foreign.count == sentences.count ? nil : CheckPass.Plan(sentences: sentences, foreign: foreign)
    }

    /// The field's main language, for paragraphs too short to tell (`LanguageDetector.fieldLanguage`); found once per
    /// pass, only when a paragraph needs it.
    private func fieldLanguage(in pass: CheckPass) -> TextLanguage {
        if let known = pass.fieldLanguage { return known }
        let found = LanguageDetector.fieldLanguage(
            paragraphs: pass.paragraphs, sentences: { SentenceSplitter.sentences(in: pass.ns, range: $0) },
            blanked: pass.blanked, detect: { detect($0) })
        pass.fieldLanguage = found
        return found
    }

    /// The paragraph's units against the cache as it is now; sentences that aren't English stand as written.
    private func units(_ plan: CheckPass.Plan, in pass: CheckPass) -> [Unit] {
        resolve(plan.sentences, ns: pass.ns, prompt: pass.options.prompt).map { u in
            guard u.entry == nil, plan.foreign.contains(u.sentences.lowerBound) else { return u }
            return Unit(sentences: u.sentences,
                        entry: .corrected(pass.ns.substring(with: plan.sentences[u.sentences.lowerBound])))
        }
    }

    /// Sends what the cache doesn't have for paragraph `p` (first the requests started ahead) and caches the replies.
    /// Returns the sentences whose request failed for this text only: not cached, no fixes.
    private func request(_ p: Int, _ plan: CheckPass.Plan, at position: Int, in pass: CheckPass) async throws -> Set<Int> {
        var failed = Set<Int>()
        func take(_ r: CheckPass.Request) async throws {
            fillAhead(from: position, awaiting: r.cost, in: pass)
            guard let reply = try await pass.reply(to: r) else { failed.formUnion(r.run); return }
            store(PostFilter.judge(input: r.span, rawOutput: reply.text), span: r.range, run: r.run,
                  sentences: plan.sentences, ns: pass.ns, prompt: pass.options.prompt)
        }
        // Taken one at a time, so a stop or a fatal error leaves the rest in `ahead`, which the end of the pass cancels.
        while let r = pass.ahead.next(for: p) {
            if pass.isStopped { r.task.cancel(); throw CancellationError() }
            try await take(r)
        }
        for run in Self.missingRuns(units(plan, in: pass), sentences: plan.sentences, cursor: pass.scope.cursor)
        where failed.isDisjoint(with: run) {
            if pass.isStopped { throw CancellationError() }
            try Task.checkCancellation()
            try await take(pass.start(run, of: plan))
        }
        return failed
    }

    /// Starts the requests of the paragraphs after `position`, planned against the cache as it is now, until the lanes
    /// are busy (the request awaited counts as one). `awaiting`: the token cost of the request being awaited.
    private func fillAhead(from position: Int, awaiting: Int, in pass: CheckPass) {
        guard pass.ahead.lanes > 1, !pass.isStopped else { return }
        var k = max(pass.ahead.position, position + 1)
        var full = false
        while !full, k < pass.selected.count, pass.ahead.count < pass.ahead.lanes - 1 {
            let p = pass.selected[k]
            guard !pass.ahead.has(p), let plan = plan(p, in: pass) else { k += 1; continue }
            var list: [CheckPass.Request] = []
            for run in Self.missingRuns(units(plan, in: pass), sentences: plan.sentences, cursor: pass.scope.cursor) {
                let cost = CheckPass.tokenCost(pass.span(run, of: plan).text)
                guard pass.ahead.count + list.count < pass.ahead.lanes - 1,
                      awaiting + pass.ahead.cost + list.map(\.cost).reduce(0, +) + cost <= pass.ahead.tokenBudget
                else { full = true; break }
                list.append(pass.start(run, of: plan))
            }
            // A paragraph that got none of its requests is looked at again next time.
            if list.isEmpty, full { break }
            pass.ahead.add(list, for: p)
            k += 1
        }
        pass.ahead.position = k
    }

    /// Puts paragraph `p` together from the cached replies and keeps its edits in `pass`.
    private func collectEdits(_ p: Int, _ plan: CheckPass.Plan, failed: Set<Int>, in pass: CheckPass) {
        let ns = pass.ns, paragraph = pass.paragraphs[p]
        let (corrected, unusable) = Self.assemble(paragraph, units: units(plan, in: pass), sentences: plan.sentences,
                                                  failed: failed, ns: ns)
        if unusable { pass.rejected += 1 }
        let chunk = ns.substring(with: paragraph)
        // The model's answer is cached before these rules; apply them to the assembled paragraph so they
        // still catch an obvious error when the model returned the text unchanged or failed for this chunk.
        let ruled = GrammarRules.apply(to: corrected)
        guard ruled != chunk else { return }
        let foreign = plan.foreign.sorted().map {
            NSRange(location: plan.sentences[$0].location - paragraph.location, length: plan.sentences[$0].length)
        }
        let typed = pass.scope.typing ? pass.scope.cursor.flatMap { SentenceSplitter.wordBeingTyped(in: ns, caret: $0) } : nil
        pass.found[p] = ProofreadEngine.edits(chunk: chunk, corrected: ruled, options: pass.options,
                                              protected: ProtectedTokens.clip(pass.protected, to: paragraph),
                                              foreign: foreign, applyRules: false)
            .map { var e = $0; e.range.location += paragraph.location; return e }
            .filter { e in typed.map { !SentenceSplitter.touchesWord(e.range, $0) } ?? true }
    }

    /// The paragraph as the model would have it: cached corrections, everything else as written. `unusable`: a part's
    /// reply was rejected or its request failed.
    private static func assemble(_ paragraph: NSRange, units: [Unit], sentences: [NSRange], failed: Set<Int>,
                                 ns: NSString) -> (text: String, unusable: Bool) {
        var corrected = ""
        var pos = paragraph.location
        var unusable = false
        // Each unit's text as written and as it goes into `corrected` (as written unless corrected).
        let unitRanges = units.map { NSUnionRange(sentences[$0.sentences.lowerBound], sentences[$0.sentences.upperBound]) }
        let written = unitRanges.map { ns.substring(with: $0) }
        let fixed = units.indices.map { i -> String in
            if case .corrected(let t)? = units[i].entry { return t }
            return written[i]
        }
        for (i, u) in units.enumerated() {
            let r = unitRanges[i]
            corrected += ns.substring(with: NSRange(location: pos, length: r.location - pos))
            switch u.entry {
            case .corrected(let t)?:
                corrected += i + 1 < units.count
                    ? SentenceSplitter.keepingSentenceEnd(written[i], t, nextWritten: written[i + 1], nextFixed: fixed[i + 1])
                    : t
            case .rejected?:
                unusable = true
                corrected += written[i]
            case nil:
                if !failed.isDisjoint(with: u.sentences) { unusable = true }
                corrected += written[i]
            }
            pos = NSMaxRange(r)
        }
        corrected += ns.substring(with: NSRange(location: pos, length: NSMaxRange(paragraph) - pos))
        return (corrected, unusable)
    }

    // MARK: Paragraph order and scope

    // MARK: Sentences and units

    struct Unit: Equatable {
        /// Sentence indices (inclusive).
        var sentences: ClosedRange<Int>
        /// The cached result; nil when the model hasn't seen this text yet.
        var entry: Cache.Entry?
    }

    /// Splits the paragraph's sentences into units: a cached sentence, a cached run of sentences (a fix
    /// joined them), or a sentence not in the cache.
    func resolve(_ sentences: [NSRange], ns: NSString, prompt: PromptChoice) -> [Unit] {
        var units: [Unit] = []
        var i = 0
        while i < sentences.count {
            var hit: Unit?
            for j in i..<min(sentences.count, i + Self.maxUnitSentences) {
                let text = ns.substring(with: NSUnionRange(sentences[i], sentences[j]))
                if let e = cache.get(Cache.Key(prompt: prompt, text: text), now: now(), rejectionTTL: rejectionTTL) {
                    hit = Unit(sentences: i...j, entry: e); break
                }
            }
            units.append(hit ?? Unit(sentences: i...i, entry: nil))
            i = units.last!.sentences.upperBound + 1
        }
        return units
    }

    /// Runs of uncached sentences next to each other: one request each. The run at (or nearest) the cursor goes first.
    static func missingRuns(_ units: [Unit], sentences: [NSRange], cursor: Int?) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        for u in units where u.entry == nil {
            if let last = runs.last, last.upperBound + 1 == u.sentences.lowerBound {
                runs[runs.count - 1] = last.lowerBound...u.sentences.upperBound
            } else {
                runs.append(u.sentences)
            }
        }
        guard let c = cursor else { return runs }
        func distance(_ run: ClosedRange<Int>) -> Int {
            let r = NSUnionRange(sentences[run.lowerBound], sentences[run.upperBound])
            return c < r.location ? r.location - c : max(0, c - NSMaxRange(r))
        }
        return runs.enumerated().sorted { (distance($0.element), $0.offset) < (distance($1.element), $1.offset) }.map(\.element)
    }

    /// Caches the judged reply for one run. A correction is split back into its sentences; sentences that a
    /// single fix spans are cached together as one unit. An entry already in the cache stays: a request started
    /// ahead (`maxConcurrentRequests`) may cover a sentence another paragraph cached meanwhile, and a reply
    /// rejected because of some other sentence must not wipe its good result.
    func store(_ verdict: PostFilter.Verdict, span: NSRange, run: ClosedRange<Int>, sentences: [NSRange],
               ns: NSString, prompt: PromptChoice) {
        func put(_ r: NSRange, _ e: Cache.Entry) {
            let key = Cache.Key(prompt: prompt, text: ns.substring(with: r))
            guard !cache.contains(key, now: now(), rejectionTTL: rejectionTTL) else { return }
            cache.set(key, e, capacity: cacheCapacity, now: now())
        }
        switch verdict {
        case .unchanged:
            for i in run { put(sentences[i], .corrected(ns.substring(with: sentences[i]))) }
        case .rejected:
            // Which sentence made the reply unusable isn't known: each gives no fixes until it changes.
            for i in run { put(sentences[i], .rejected) }
        case .corrected(let fixed):
            let spanText = ns.substring(with: span)
            // Relative to the span.
            let local = run.map { NSRange(location: sentences[$0].location - span.location, length: sentences[$0].length) }
            // Merged: changes one space apart are one edit, so a change at a sentence's end together with one
            // at the next sentence's start ("product. Like" → "product like") is one edit across the boundary.
            // Cached apart, each half would later come back alone ("product. Like" → "product Like").
            let edits = Diff.edits(from: spanText, to: fixed, merge: true)
            // Each edit belongs to the sentences it touches (first...last); an edit in the space between
            // two sentences, or across it, joins them into one unit.
            var joinsNext = [Bool](repeating: false, count: local.count)
            var owner: [Int] = []  // edit index → its first sentence
            for e in edits {
                let start = e.range.location, end = NSMaxRange(e.range)
                let first = local.lastIndex { $0.location <= start } ?? 0
                let last = max(first, local.firstIndex { NSMaxRange($0) >= end } ?? local.count - 1)
                for k in first..<last { joinsNext[k] = true }
                owner.append(first)
            }
            // Two edits with only spaces, quotes or brackets between them, in neighbouring sentences, are one
            // join too ("left. \"Like" → "left, \"like": the quote keeps the diff from merging them).
            let spanNS = spanText as NSString
            for (e, f) in zip(edits, edits.dropFirst()) {
                let gap = NSRange(location: NSMaxRange(e.range), length: f.range.location - NSMaxRange(e.range))
                guard gap.length >= 0, NSMaxRange(gap) <= spanNS.length,
                      spanNS.substring(with: gap).allSatisfy({ !$0.isLetter && !$0.isNumber }) else { continue }
                let a = local.firstIndex { NSMaxRange($0) >= NSMaxRange(e.range) } ?? local.count - 1
                let b = local.lastIndex { $0.location <= f.range.location } ?? 0
                for k in a..<max(a, b) { joinsNext[k] = true }
            }
            var k = 0
            while k < local.count {
                var m = k
                while m + 1 < local.count, joinsNext[m] { m += 1 }
                let unit = NSUnionRange(local[k], local[m])
                let inside = edits.indices.filter { (k...m).contains(owner[$0]) }
                    .map { var e = edits[$0]; e.range.location -= unit.location; return e }
                let original = (spanText as NSString).substring(with: unit)
                let abs = NSRange(location: unit.location + span.location, length: unit.length)
                put(abs, .corrected(SentenceSplitter.restoringEnd(original, Diff.apply(inside, to: original))))
                k = m + 1
            }
        }
    }

    // MARK: Cache

    struct Cache {
        struct Key: Hashable {
            /// The prompt the reply came from: a different prompt (US/UK, the shared prompt) is a different reply.
            var prompt: PromptChoice
            var text: String
        }

        enum Entry: Equatable {
            /// The model's text for the unit after `PostFilter.judge`; equal to the original when unchanged.
            case corrected(String)
            /// The reply was unusable: no fixes until the text changes.
            case rejected
        }

        private var map: [Key: (entry: Entry, used: Int, storedAt: Date)] = [:]
        private var clock = 0

        var count: Int { map.count }

        func contains(_ key: Key, now: Date = Date(), rejectionTTL: TimeInterval = 300) -> Bool {
            guard let hit = map[key] else { return false }
            if hit.entry == .rejected, now.timeIntervalSince(hit.storedAt) >= rejectionTTL { return false }
            return true
        }

        mutating func get(_ key: Key, now: Date = Date(), rejectionTTL: TimeInterval = 300) -> Entry? {
            guard let hit = map[key] else { return nil }
            if hit.entry == .rejected, now.timeIntervalSince(hit.storedAt) >= rejectionTTL {
                map.removeValue(forKey: key)
                return nil
            }
            clock += 1
            map[key] = (hit.entry, clock, hit.storedAt)
            return hit.entry
        }

        mutating func set(_ key: Key, _ entry: Entry, capacity: Int, now: Date = Date()) {
            clock += 1
            map[key] = (entry, clock, now)
            guard map.count > capacity else { return }
            let drop = map.sorted { $0.value.used < $1.value.used }.prefix(max(1, map.count / 4)).map(\.key)
            for k in drop { map.removeValue(forKey: k) }
        }

        mutating func removeAll() { map.removeAll() }
    }
}
