import AppKit
import GrammarCore

/// The checks of a live review: hands the text to the session's scheduler after each edit, in order, and starts
/// DeepSeek's translation of Chinese early. Results go back to the review through the scheduler's closure.
@MainActor
final class LiveChecks {
    private let settings: AppSettings
    private let checks: ChecksController
    /// The last request to the scheduler; the next one waits for it.
    private var chain: Task<Void, Never>?
    private let earlyCloud = EarlyTranslationTracker()

    init(settings: AppSettings, checks: ChecksController) {
        self.settings = settings
        self.checks = checks
    }

    /// The gates of ⌃⌥G, checked again before every live re-check: the text goes to the model again.
    func allowed(_ s: ReviewSession) -> Bool {
        guard settings.underlineAsYouType, !s.snapshot.surface.isSecure else { return false }
        let bundle = s.snapshot.bundleID
        if s.auto { return settings.autoCheckAllowed(bundle) }
        return settings.appMode(bundle) != .off
    }

    /// Hands the session's text to its scheduler (`ReviewController.requestLiveCheck`).
    func request(_ s: ReviewSession, typing: Bool, now: Bool) {
        // The model went away or switched during the review: stop sending live checks on the stale pipeline.
        guard let scheduler = s.scheduler, checks.canCheck, checks.isCurrent(s.pipeline) else { return }
        let text = s.list.text
        let surface = s.snapshot.surface
        let caret = surface.selection()?.location
        let options = settings.checkOptions(for: s.snapshot.bundleID)
        let pipeline = s.pipeline
        // A hotkey review covers the whole field; an automatic one, what's on screen around the caret.
        let power = PowerPolicy.resolve(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let scope: CheckPipeline.Scope = s.auto
            ? .init(cursor: caret, visible: surface.visibleCharacterRange(), maxLength: power.autoMaxLength, typing: typing)
            : .init(cursor: caret, maxLength: .max, typing: typing)
        let previous = chain
        chain = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await pipeline.setOptions(options)
            guard !Task.isCancelled else { return }
            if now {
                await scheduler.checkNow(text, scope: scope)
            } else {
                await scheduler.textChanged(text, scope: scope)
            }
        }
    }

    /// The part of the text the review of a pass covers: an automatic review, what's on screen.
    func covered(_ s: ReviewSession) -> NSRange? {
        s.auto ? s.snapshot.surface.visibleCharacterRange() : nil
    }

    func startEarlyTranslation(of s: ReviewSession) {
        earlyCloud.startIfNeeded(for: s.list.text, within: covered(s), checks: checks)
    }

    func takeEarlyTranslation(for text: String, within: NSRange?) -> Task<AdvancedChecker.Result, Error>? {
        earlyCloud.take(for: text, within: within)
    }

    /// The field now holds `text`: an early translation of another text is stopped.
    func textChanged(to text: String) { earlyCloud.invalidateIfMismatch(with: text) }

    func cancelEarlyTranslation() { earlyCloud.cancel() }

    /// The review ended: stops what it asked for, then its scheduler, once the last request has let go of it.
    func stop(_ scheduler: CheckScheduler?) {
        let last = chain
        chain?.cancel()
        chain = nil
        earlyCloud.cancel()
        guard let scheduler else { return }
        Task {
            await last?.value
            await scheduler.cancel()
        }
    }
}
