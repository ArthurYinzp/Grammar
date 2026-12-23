import Foundation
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
