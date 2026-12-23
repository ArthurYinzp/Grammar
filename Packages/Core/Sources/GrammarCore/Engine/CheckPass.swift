import Foundation

/// The state of one `CheckPipeline.check`: the text and settings it runs on, what it has found, and the requests started
/// ahead. Made and used by one pass, inside the pipeline actor.
final class CheckPass {
    /// A paragraph's sentences, and which of them aren't English: never sent, never cached, no edits inside them.
    struct Plan {
        var sentences: [NSRange]
        var foreign: Set<Int>
    }

    /// One model request: a run of a paragraph's sentences.
    struct Request {
        var run: ClosedRange<Int>
        var span: String
        var range: NSRange
        var task: Task<ModelReply, Error>
        var cost: Int { CheckPass.tokenCost(span) }
    }

    /// Worst-case tokens of one request: the ~200-token prompt and wrapper, the text, and a reply as long as
    /// `LLMClient.maxTokens` allows, counting one token per UTF-16 unit (dense scripts come close: 1.08 per
    /// character measured for Chinese).
    static func tokenCost(_ span: String) -> Int { 2 * span.utf16.count + 300 }

    let ns: NSString
    let options: CheckOptions
    let scope: CheckScope
    let paragraphs: [NSRange]
    /// Paragraph indices to check, in check order.
    let selected: [Int]
    let protected: [NSRange]
    /// The text with code and links blanked, for telling languages.
    let blanked: NSString

    private let client: any Corrector
    private let system: String
    private let control: PassControl?

    var fieldLanguage: TextLanguage?
    /// Paragraph index → its plan, once made (nil inside: it sends nothing).
    var plans: [Int: Plan?] = [:]
    var ahead: Lookahead

    /// Paragraph index → edits (absolute).
    var found: [Int: [Edit]] = [:]
    var covered: [NSRange] = []
    var rejected = 0, skipped = 0, foreignChunks = 0, protectedChunks = 0
    private var requests = 0

    init(_ text: String, options: CheckOptions, client: any Corrector, scope: CheckScope, control: PassControl?,
         lanes: Int, tokenBudget: Int) {
        ns = text as NSString
        self.options = options
        self.client = client
        self.scope = scope
        self.control = control
        system = Prompt.system(for: options)
        paragraphs = ParagraphSplitter.paragraphs(in: text)
        // Code blocks come from the whole text, graded once (this runs off the main thread: no scan cap).
        let blocks = options.protectTokens && scope.protectBlocks ? CodeDetector.blocks(in: text) : []
        // One scan for both: the protected ranges, and the same without non-Latin words for blanking.
        let tokens = ProtectedTokens.rangesWithAndWithoutWords(in: text, extra: blocks)
        protected = options.protectTokens ? tokens.all : []
        blanked = LanguageGate.blanked(text, ranges: tokens.withoutWords)
        selected = scope.order(paragraphs)
        ahead = Lookahead(lanes: lanes, tokenBudget: tokenBudget)
    }

    var isStopped: Bool { control?.isStopped == true }

    func span(_ run: ClosedRange<Int>, of plan: Plan) -> (text: String, range: NSRange) {
        let range = NSUnionRange(plan.sentences[run.lowerBound], plan.sentences[run.upperBound])
        return (ns.substring(with: range), range)
    }

    /// Sends the sentences `run` of `plan`.
    func start(_ run: ClosedRange<Int>, of plan: Plan) -> Request {
        let (text, range) = span(run, of: plan)
        let client = client, system = system
        return Request(run: run, span: text, range: range, task: Task { try await client.correct(text, system: system) })
    }

    /// Awaits the reply; nil when the request failed for this text only. A fatal failure (a bad key) throws.
    func reply(to r: Request) async throws -> ModelReply? {
        control?.setInFlight(r.span)
        defer { control?.setInFlight(nil) }
        requests += 1
        do {
            let reply = try await withTaskCancellationHandler { try await r.task.value } onCancel: { r.task.cancel() }
            return reply.truncated ? nil : reply
        } catch let e as ModelFailure {
            if e.fatal { throw e }
            return nil
        }
    }

    func result(complete: Bool) -> CheckResult {
        CheckResult(edits: found.keys.sorted().flatMap { found[$0]! }, rejectedChunks: rejected,
                    skippedChunks: skipped, foreignChunks: foreignChunks, protectedChunks: protectedChunks,
                    deferredChunks: paragraphs.count - selected.count, requests: requests, complete: complete,
                    covered: covered.sorted { $0.location < $1.location }, totalChunks: selected.count)
    }

    /// Requests started before their paragraph's turn, by paragraph: each is used when its paragraph's turn comes.
    struct Lookahead {
        let lanes: Int
        let tokenBudget: Int
        /// Where in `selected` to look ahead from.
        var position = 0
        private(set) var count = 0
        private(set) var cost = 0
        private var requests: [Int: [Request]] = [:]

        init(lanes: Int, tokenBudget: Int) {
            self.lanes = lanes
            self.tokenBudget = tokenBudget
        }

        func has(_ paragraph: Int) -> Bool { requests[paragraph] != nil }

        mutating func add(_ list: [Request], for paragraph: Int) {
            requests[paragraph] = list
            count += list.count
            cost += list.map(\.cost).reduce(0, +)
        }

        /// Takes the paragraph's next request out.
        mutating func next(for paragraph: Int) -> Request? {
            guard let first = requests[paragraph]?.first else { return nil }
            requests[paragraph]!.removeFirst()
            count -= 1
            cost -= first.cost
            return first
        }

        func cancelAll() {
            for list in requests.values { for r in list { r.task.cancel() } }
        }
    }
}
