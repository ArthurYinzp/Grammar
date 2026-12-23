import Foundation

/// Shared between a `CheckScheduler` and the pass it started: the scheduler stops the pass when the text
/// changes, and reads which text the pass is waiting on, to cancel that request when the text is gone.
public final class PassControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var inFlight: String?

    public init() {}

    public var isStopped: Bool { lock.withLock { stopped } }
    public func stop() { lock.withLock { stopped = true } }

    /// The text of the request the pass is waiting on, if any.
    public var inFlightText: String? { lock.withLock { inFlight } }
    func setInFlight(_ text: String?) { lock.withLock { inFlight = text } }
}

/// Runs `CheckPipeline` passes as the user types: waits for a typing pause, runs one pass at a time,
/// and drops passes for text that's gone.
///
/// - Each `textChanged` restarts the pause timer (`delay`, ~450 ms).
/// - A running pass is stopped before its next request. The request it's waiting on is cancelled too
///   when its text is no longer in the field (the user edited that sentence); otherwise it finishes and
///   its result is cached for the next pass.
/// - `onUpdate` gets partial results after each paragraph and a final one (`done`). It's called off the
///   main thread. The receiver must still check that `Update.text` is the field's current text before
///   showing anything: an update can race with the next keystroke.
public actor CheckScheduler {
    public struct Update: Sendable {
        /// Increases with every `textChanged`, `checkNow` and `cancel`; only the latest matters.
        public var generation: Int
        /// The text the result's ranges refer to.
        public var text: String
        public var result: CheckPipeline.Result?
        /// A check that failed as a whole (server down, bad key).
        public var error: String?
        /// True for the last update of a pass.
        public var done: Bool
    }

    public let pipeline: CheckPipeline
    public let delay: Duration
    public let adaptiveDebounce: Bool
    private let onPassStart: (@Sendable (String) -> Void)?
    private let onUpdate: @Sendable (Update) -> Void
    private var generation = 0
    private var debounce: Task<Void, Never>?
    private var pass: Task<Void, Never>?
    private var control: PassControl?

    public init(pipeline: CheckPipeline, delay: Duration = .milliseconds(450),
                adaptiveDebounce: Bool = false,
                onPassStart: (@Sendable (String) -> Void)? = nil,
                onUpdate: @escaping @Sendable (Update) -> Void) {
        self.pipeline = pipeline
        self.delay = delay
        self.adaptiveDebounce = adaptiveDebounce
        self.onPassStart = onPassStart
        self.onUpdate = onUpdate
    }

    /// Computes a typing-aware debounce from `base`:
    /// - Right after sentence-ending punctuation, a newline, or freshly committed Chinese text (IME commit):
    ///   checks sooner (~60% of `base`, min 200ms).
    /// - Mid-word (`wordBeingTyped != nil`): waits slightly longer (`base + 200ms`) to avoid speculative
    ///   mid-word model calls.
    public static func adaptiveDelay(base: Duration, text: String, scope: CheckPipeline.Scope) -> Duration {
        guard scope.typing, base > .zero else { return base }
        let ns = text as NSString
        let caret = min(max(0, scope.cursor ?? ns.length), ns.length)
        if SentenceSplitter.wordBeingTyped(in: ns, caret: caret) != nil {
            return base + .milliseconds(200)
        }
        if isAfterSentenceBoundary(in: ns, caret: caret) || isAfterCommittedChinese(in: ns, caret: caret) {
            let comps = base.components
            let totalMs = comps.seconds * 1_000 + comps.attoseconds / 1_000_000_000_000_000
            let fasterMs = max(200, (totalMs * 3) / 5)
            return .milliseconds(min(totalMs, fasterMs))
        }
        return base
    }

    private static func isAfterCommittedChinese(in ns: NSString, caret: Int) -> Bool {
        guard caret > 0 else { return false }
        let before = ns.substring(to: caret).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard let last = before.unicodeScalars.last else { return false }
        return ScriptChecks.isChinese(last)
    }

    private static func isAfterSentenceBoundary(in ns: NSString, caret: Int) -> Bool {
        guard caret > 0 else { return false }
        let before = ns.substring(to: caret)
        guard before.rangeOfCharacter(from: .letters) != nil else { return false }
        if before.last == "\n" || before.last == "\r" { return true }
        let trimmed = before.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'”’)]»」』"))
        guard let last = trimmed.last else { return false }
        return ".!?。！？".contains(last)
    }

    /// The field's text changed: check it after a typing pause.
    public func textChanged(_ text: String, scope: CheckPipeline.Scope = .init()) {
        let wait = adaptiveDebounce ? Self.adaptiveDelay(base: delay, text: text, scope: scope) : delay
        schedule(text, scope: scope, after: wait)
    }

    /// Check now, without waiting for a pause (focus moved to a field, the hotkey).
    public func checkNow(_ text: String, scope: CheckPipeline.Scope = .init()) {
        schedule(text, scope: scope, after: .zero)
    }

    /// Stop everything (the field lost focus, the app was paused). Cancels the request in flight.
    public func cancel() {
        generation += 1
        debounce?.cancel()
        debounce = nil
        control?.stop()
        pass?.cancel()
    }

    public var currentGeneration: Int { generation }

    private func schedule(_ text: String, scope: CheckPipeline.Scope, after wait: Duration) {
        generation += 1
        let gen = generation
        debounce?.cancel()
        if let control {
            control.stop()
            if let waiting = control.inFlightText, !text.contains(waiting) { pass?.cancel() }
        }
        debounce = Task { [weak self] in
            if wait > .zero {
                do { try await Task.sleep(for: wait) } catch { return }
            }
            await self?.start(gen, text: text, scope: scope)
        }
    }

    private func start(_ gen: Int, text: String, scope: CheckPipeline.Scope) {
        guard gen == generation else { return }
        let previous = pass
        let control = PassControl()
        self.control = control
        pass = Task { [pipeline, onPassStart, onUpdate] in
            // One pass at a time: a stopped pass ends after its current request, and cancelling the new pass
            // cancels `previous` too so a superseded task is never orphaned.
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            guard !control.isStopped, !Task.isCancelled else { return }
            onPassStart?(text)
            do {
                let r = try await pipeline.check(text, scope: scope, control: control) { partial in
                    if !control.isStopped { onUpdate(Update(generation: gen, text: text, result: partial, error: nil, done: false)) }
                }
                if !control.isStopped {
                    onUpdate(Update(generation: gen, text: text, result: r, error: nil, done: true))
                }
            } catch {
                // Stopped or cancelled passes end quietly; anything else is a real failure.
                if !control.isStopped, !Task.isCancelled {
                    onUpdate(Update(generation: gen, text: text, result: nil,
                                    error: error.localizedDescription, done: true))
                }
            }
        }
    }
}
