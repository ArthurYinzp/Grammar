import Foundation
import GrammarCore

/// Runs a set of checks on one text: all at once, paragraph checks cached per paragraph (like `AdvancedChecker`,
/// so typing re-runs only the paragraph that changed), cancelled with the task that awaits it, and the findings
/// merged by priority (`merge`).
public actor CheckRunner {
    public struct Result: Sendable {
        /// Merged findings, in reading order, no two overlapping.
        public var findings: [Finding]
        public var insights: [Insight]
        /// The paragraphs every finding check covered (their intersection is what the result speaks for).
        public var covered: [NSRange]
        /// Checks that threw (the others still answered), with the error's text.
        public var errors: [CheckID: String]
        public var sent: Int
        public var failed: Int
    }

    /// Cache key excludes `personalDictionary` and `rubric` so updating personal words re-filters warm
    /// paragraph replies without invalidating the LLM cache. A *removed* word does invalidate (`Entry`).
    private struct CacheContext: Hashable {
        var variant: EnglishVariant
        var targetTone: Tone?
        var citationStyle: CitationStyle?
        var styleGuide: StyleGuide
        var audience: String
        var domain: WritingDomain?

        init(_ ctx: CheckContext) {
            variant = ctx.variant
            targetTone = ctx.targetTone
            citationStyle = ctx.citationStyle
            styleGuide = ctx.styleGuide
            audience = ctx.audience
            domain = ctx.domain
        }
    }

    private struct Key: Hashable {
        var check: CheckID
        var cacheKey: String
        var paragraph: String
        var context: CacheContext
    }

    /// The findings were already validated against `dictionary`: what a since-removed word suppressed is missing from
    /// them, so they only serve a dictionary that still holds every one of those words.
    private struct Entry {
        var output: CheckOutput
        var dictionary: Set<String>
    }

    private var cache: [Key: Entry] = [:]
    private var order: [Key] = []
    public static let cacheLimit = 2000

    public init() {}

    public func clearCache() {
        cache = [:]
        order = []
    }

    /// Runs `checks` on `input`. Non-paragraph checks and paragraph-check cache misses run concurrently
    /// (bounded by `input.lanes`). A fatal LLM error (bad key, no credit) is reported for that check only.
    public func run(_ checks: [any Check], on input: CheckInput) async throws -> Result {
        var outputs: [(index: Int, descriptor: CheckDescriptor, output: CheckOutput)] = []
        var errors: [CheckID: String] = [:]
        var failedFindingParagraphCheck = false
        let indexed = Array(checks.enumerated())

        try await withThrowingTaskGroup(of: (Int, CheckDescriptor, CheckOutput?, String?).self) { group in
            for (idx, check) in indexed {
                let d = check.descriptor
                if let pc = check as? any ParagraphCheck {
                    group.addTask {
                        do { return (idx, d, try await self.runCached(pc, input: input), nil) } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return (idx, d, nil, error.localizedDescription)
                        }
                    }
                } else {
                    group.addTask {
                        do { return (idx, d, try await check.run(input), nil) } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return (idx, d, nil, error.localizedDescription)
                        }
                    }
                }
            }
            for try await (idx, d, output, error) in group {
                if let output { outputs.append((idx, d, output)) }
                if let error {
                    errors[d.id] = error
                    if d.output != .insight && d.scope != .document { failedFindingParagraphCheck = true }
                }
            }
        }
        try Task.checkCancellation()
        // Restore input order so tie-breaking in `merge` and insight order are deterministic across runs.
        outputs.sort { $0.index < $1.index }
        let findings = Self.merge(outputs.map { _, descriptor, output in
            let isRemote = descriptor.engine == .cloudLLM
            let isUserRule = descriptor.isUserRule || descriptor.id == .styleGuide
            let tagged = output.findings.map { f -> Finding in
                var copy = f
                copy.isRemote = f.isRemote || isRemote
                copy.isUserRule = f.isUserRule || isUserRule
                copy.priority = max(f.priority, descriptor.priority)
                return copy
            }
            return (descriptor.priority, tagged)
        })
        // Only paragraph/sentence finding checks report paragraph coverage; whole-document checks leave `covered`
        // empty by design and must not wipe out paragraph coverage from healthy paragraph checks.
        let coveredLists = outputs.filter { $0.descriptor.output != .insight && $0.descriptor.scope != .document }.map(\.output.covered)
        let covered: [NSRange] = failedFindingParagraphCheck ? []
            : (coveredLists.first.map { first in first.filter { p in coveredLists.allSatisfy { $0.contains(p) } } } ?? [])
        return Result(findings: findings, insights: outputs.flatMap(\.output.insights),
                      covered: covered,
                      errors: errors, sent: outputs.reduce(0) { $0 + $1.output.sent },
                      failed: outputs.reduce(0) { $0 + $1.output.failed })
    }

    /// A paragraph check through the cache: only paragraphs not seen with the same context are run,
    /// fanned out concurrently across `input.lanes`.
    private func runCached(_ check: any ParagraphCheck, input: CheckInput) async throws -> CheckOutput {
        let ns = input.text as NSString
        let protected = input.protected
        let cacheContext = CacheContext(input.context)
        let ranges = Paragraphs.ranges(in: input.text, within: input.within).filter { !ProtectedTokens.covers(protected, $0) }
        var cachedHits: [String: CheckOutput] = [:]
        var missingOrder: [String] = []
        var missingSet = Set<String>()
        for p in ranges {
            let s = ns.substring(with: p)
            if cachedHits[s] != nil { continue }
            let key = Key(check: check.descriptor.id, cacheKey: check.cacheKey, paragraph: s, context: cacheContext)
            if let existing = hit(key, input.context) {
                cachedHits[s] = existing
            } else if missingSet.insert(s).inserted {
                missingOrder.append(s)
            }
        }

        var transientOutputs: [String: CheckOutput] = [:]
        if !missingOrder.isEmpty {
            let lanes = max(1, input.lanes)
            let ctx = input.context
            var nextIndex = 0
            var fatal: Error?
            await withTaskGroup(of: (String, CheckOutput?, Error?).self) { group in
                func scheduleNext() {
                    guard nextIndex < missingOrder.count else { return }
                    let paragraph = missingOrder[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            let local = try await check.runParagraph(paragraph, context: ctx)
                            return (paragraph, local, nil)
                        } catch let e as LLMClient.Failure where !e.fatal {
                            return (paragraph, CheckOutput(failed: 1, sent: 1), nil)
                        } catch {
                            return (paragraph, nil, error)
                        }
                    }
                }
                for _ in 0..<min(lanes, missingOrder.count) { scheduleNext() }
                while let (paragraph, local, error) = await group.next() {
                    if let error {
                        fatal = error
                        group.cancelAll()
                        break
                    }
                    if let local {
                        if local.failed == 0 {
                            let key = Key(check: check.descriptor.id, cacheKey: check.cacheKey,
                                          paragraph: paragraph, context: cacheContext)
                            remember(key, Entry(output: local, dictionary: ctx.personalDictionary.words))
                        }
                        transientOutputs[paragraph] = local
                    }
                    if !Task.isCancelled { scheduleNext() }
                }
            }
            if let fatal { throw fatal }
            try Task.checkCancellation()
        }

        let dict = input.context.personalDictionary
        var counted = Set<String>()
        var out = CheckOutput()
        for p in ranges {
            let s = ns.substring(with: p)
            let key = Key(check: check.descriptor.id, cacheKey: check.cacheKey, paragraph: s, context: cacheContext)
            var local: CheckOutput
            if let fresh = transientOutputs[s] {
                local = fresh
                if !counted.insert(s).inserted {
                    local.sent = 0
                    local.failed = 0
                }
            } else if let hit = cachedHits[s] ?? hit(key, input.context) {
                local = hit
                local.sent = 0
                local.failed = 0
            } else {
                continue
            }
            if !dict.words.isEmpty && !local.findings.isEmpty {
                local.findings = local.findings.filter { !dict.filter([$0.edit]).isEmpty }
            }
            out.append(local, at: p, protected: protected, in: ns)
        }
        return out
    }

    private func hit(_ key: Key, _ context: CheckContext) -> CheckOutput? {
        guard let entry = cache[key], entry.dictionary.isSubset(of: context.personalDictionary.words) else { return nil }
        return entry.output
    }

    private func remember(_ key: Key, _ output: Entry) {
        if cache[key] == nil { order.append(key) }
        cache[key] = output
        while order.count > Self.cacheLimit { cache[order.removeFirst()] = nil }
    }

    /// Findings of several checks as one list. Overlapping candidates are arbitrated with `ConflictArbiter` so
    /// `CheckRunner` and `FixList` enforce the same tier order: user rules > correctness errors > subjective
    /// suggestions/preferences. Losing replacements for the same span are retained as alternatives.
    public static func merge(_ lists: [(priority: Int, findings: [Finding])]) -> [Finding] {
        struct Candidate {
            var priority: Int
            var sequence: Int
            var finding: Finding
            var fix: Fix
        }
        func asFix(_ finding: Finding, priority: Int) -> Fix {
            let source: FixSource = finding.check == .proofread
                ? .local
                : (finding.check == .dualReview ? .advanced : .checks)
            return Fix(edit: finding.edit, category: finding.category, reason: finding.reason,
                       status: .pending, source: source, checkID: finding.check.rawValue,
                       ruleID: finding.ruleID, severity: finding.severity, confidence: finding.confidence,
                       alternatives: finding.alternatives, canAutoApply: finding.canAutoApply,
                       isRemote: finding.isRemote,
                       isUserRule: finding.isUserRule || finding.check == .styleGuide,
                       priority: max(finding.priority, priority))
        }
        var sequence = 0
        var candidates: [Candidate] = []
        for (priority, findings) in lists {
            for finding in findings {
                var tagged = finding
                tagged.priority = max(finding.priority, priority)
                candidates.append(Candidate(priority: tagged.priority, sequence: sequence,
                                            finding: tagged, fix: asFix(tagged, priority: tagged.priority)))
                sequence += 1
            }
        }
        let ranked = candidates.sorted { a, b in
            if ConflictArbiter.shouldReplace(candidate: a.fix, existing: b.fix) { return true }
            if ConflictArbiter.shouldReplace(candidate: b.fix, existing: a.fix) { return false }
            if a.priority != b.priority { return a.priority > b.priority }
            return a.sequence < b.sequence
        }
        var kept: [Finding] = []
        for candidate in ranked {
            let f = candidate.finding
            if let i = kept.firstIndex(where: { k in
                k.edit == f.edit || NSIntersectionRange(k.edit.range, f.edit.range).length > 0
                    || (k.edit.range.location == f.edit.range.location && (k.edit.range.length == 0 || f.edit.range.length == 0))
            }) {
                // Keep a different replacement for the same span as an alternative, but never duplicate the edit.
                if kept[i].edit.range == f.edit.range, kept[i].edit.replacement != f.edit.replacement,
                   !kept[i].alternatives.contains(f.edit.replacement), kept[i].alternatives.count < 2 {
                    kept[i].alternatives.append(f.edit.replacement)
                }
                continue
            }
            kept.append(f)
        }
        return kept.sorted { $0.edit.range.location < $1.edit.range.location }
    }
}
