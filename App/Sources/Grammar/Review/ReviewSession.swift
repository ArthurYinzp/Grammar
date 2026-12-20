import AppKit
import GrammarCore

/// A finished check the user is reviewing (design_code.md §5.1). Fixes can be applied or ignored in any
/// order; `list` tracks their state and keeps the ranges of later fixes in step with the field.
struct ReviewSession {
    enum Mode {
        /// Underlines in the field; the card opens on a click (design_code.md §5.3, §5.4).
        case underlines
        /// The app gives no text bounds: the card opens below the field on the first fix and steps
        /// through the fixes (the stage 3 flow).
        case fallback
    }
    let snapshot: FieldSnapshot
    /// Where the checked text starts in the field (UTF-16).
    let scopeLocation: Int
    /// Island style (§5.6): the island shows the current fix by itself and takes the keys; underlines
    /// (when the app gives bounds) mark the fixes and a click on one makes it current.
    var island: Bool
    var mode: Mode = .fallback
    /// The whole field value as Grammar expects it: the snapshot, plus every fix written so far, as
    /// the app reported it after the last write. Anything else means the user edited the field.
    var fieldText: String
    /// The whole text the fix ranges refer to (outside a live review): the snapshot with every fix Grammar
    /// wrote, computed, never read back. A surface whose text changes without edits writes only while it
    /// still holds exactly this (`TextSurface.replace(expected:)`).
    var basis: String
    /// When the last fix was written. Apps that update their value late (Chromium) get a moment to settle.
    var lastWrite: Date?
    /// The rect of the last underlined one-line fix, compared on each tick to notice silent layout changes.
    var probe: (fix: Int, rect: CGRect)?
    /// The fixes, with ranges relative to `list.text` (the checked text with the fixes applied so far).
    var list: FixList
    /// Model name and check time for the card's lock line.
    let modelName: String
    /// The provider when a cloud model checked the text (the card shows a cloud instead of the lock).
    let cloudProvider: CloudProvider?
    /// Remote provider name for a non-DeepSeek model such as Ollama.
    let remoteName: String?
    let checkDuration: TimeInterval
    /// Set by `ReviewController.open`; late results of older sessions drop themselves.
    var id = 0
    /// Typing may update this review (Milestone B): the whole field was checked with Apple Intelligence,
    /// and "Underline mistakes as I type" is on. `startLive` decides once the mode is known.
    let liveEligible: Bool
    /// The check's pipeline: its sentence cache makes the re-checks cheap.
    let pipeline: CheckPipeline
    /// Started by the automatic check (FocusTracker), not the hotkey: underlines only (never the card below
    /// the field), the island doesn't take the keys until a click, and with nothing pending the review
    /// stays up quietly until focus leaves the field.
    var auto = false
    /// Typing updates the review instead of ending it: the fixes follow the text and the edited sentences
    /// are checked again after a pause (card or bubble style, with underlines).
    var live = false
    var scheduler: CheckScheduler?
    /// A fix in this session needed the paste fallback: later writes paste straight away (`pasteOnly`).
    /// The clipboard is restored after each apply (`Clipboard`), not when the session ends.
    var usedPaste = false
    var logged = false
    /// Dual mode: the AI rate for the checked text, and the provider/model that reviewed it.
    var aiRate: AIRateNote?
    var reviewProvider: String?
    var reviewModel: String?

    /// Edits the user makes in the field end the session: with underlines, or in island style (which
    /// shows fixes even without underlines).
    var watchesEdits: Bool { mode == .underlines || island }
}

/// Dual mode's AI rate as the card shows it: the score and the sentences that read most machine-written.
struct AIRateNote: Equatable {
    var score: Int
    var sentences: [String]
}
