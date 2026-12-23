import AppKit
import GrammarCore

/// Shared parallel Han/Chinese early-translation tracker used by both `AutomaticCheck` and `ReviewController` live passes.
/// Eliminates duplicated `earlyCloud` / `startEarlyTranslationIfNeeded` / `takeEarlyCloud` logic.
@MainActor
final class EarlyTranslationTracker {
    private var inFlight: (text: String, within: NSRange?, task: Task<AdvancedChecker.Result, Error>)?

    deinit {
        inFlight?.task.cancel()
    }

    func startIfNeeded(for text: String, within: NSRange?, checks: ChecksController) {
        guard AdvancedCheck.containsHan(text) else { return }
        if let existing = inFlight, existing.text == text, existing.within == within { return }
        guard let reviewer = checks.dualReviewer(for: text) else { return }
        inFlight?.task.cancel()
        let context = checks.advancedContext(for: text)
        inFlight = (text, within, Task { try await reviewer.check(text, within: within, context: context) })
    }

    func invalidateIfMismatch(with text: String) {
        if inFlight?.text != text {
            cancel()
        }
    }

    func take(for text: String, within: NSRange? = nil) -> Task<AdvancedChecker.Result, Error>? {
        guard let existing = inFlight else { return nil }
        inFlight = nil
        if existing.text == text, existing.within == within { return existing.task }
        existing.task.cancel()
        return nil
    }

    func cancel() {
        inFlight?.task.cancel()
        inFlight = nil
    }
}

/// Consolidates all transient per-session timers, watchers, scroll detectors, and work items owned by `ReviewController`
/// so `endSession()` tears down and resets every piece of session state in one atomic call without leaks or carryover.
@MainActor
struct ReviewSessionRuntime {
    var watcher: FieldWatcher?
    var relayout: DispatchWorkItem?
    var focusGraceWork: FocusGraceToken?
    var settling: (marks: [UnderlineMark], tries: Int)?
    var scrollChanges = ScrollChangeDetector()
    var lastTextMove: Date?
    var lastSyncCarried = false
    var restCheckDue = false
    var valueCheck: DispatchWorkItem?
    var scrollCheck: DispatchWorkItem?
    var liveChain: Task<Void, Never>?
    let earlyCloud = EarlyTranslationTracker()
    var moveOnWatch: (since: Date, app: String)?
    var reopenCard: (id: Int, since: Date, app: String)?
    var reopenCardWork: DispatchWorkItem?
    var reopenID = 0

    mutating func reset() {
        liveChain?.cancel()
        liveChain = nil
        earlyCloud.cancel()
        focusGraceWork?.cancel()
        focusGraceWork = nil
        settling = nil
        scrollChanges = ScrollChangeDetector()
        lastTextMove = nil
        lastSyncCarried = false
        restCheckDue = false
        reopenCardWork?.cancel()
        reopenCardWork = nil
        reopenCard = nil
        watcher?.stop()
        watcher = nil
        relayout?.cancel()
        relayout = nil
        valueCheck?.cancel()
        valueCheck = nil
        scrollCheck?.cancel()
        scrollCheck = nil
    }
}
