import AppKit
import GrammarCore

/// The narrow way into the review for the checks that feed it (`CheckCoordinator`, `AutomaticCheck`,
/// `ChecksController`): open it, merge findings into it, end it. Underlines, popups and writes stay inside.
@MainActor
protocol ReviewPresenting: AnyObject {
    /// The review on screen, or nil.
    var session: ReviewSession? { get }
    /// The user may be working in one of the review's popups, so focus missing from the field isn't a leave.
    var holdsFocus: Bool { get }
    /// A popup of the review is currently visible on screen.
    var isShowingPopup: Bool { get }
    /// Closes the card/bubble while keeping underlines intact.
    func closeCard(_ why: String?)
    /// Shows `s`. Returns its id, or nil when it ended at once. `live`: typing may update it from now on.
    @discardableResult func open(_ s: ReviewSession, live: Bool) -> Int?
    /// Changes the review `id` with late findings and redraws what changed. Nothing happens when that review is over.
    /// `why` names the change in the log when it takes the open card's fix away.
    func merge(into id: Int, why: String, _ change: (inout ReviewSession) -> Void)
    /// Everything that was to be merged into the review `id` has arrived.
    func followEnded(_ id: Int)
    /// The first automatic pass goes on: the fixes of the paragraphs it just covered.
    func mergePass(edits: [Edit], covered: [NSRange])
    /// Typing updates the review from now on, if it is eligible.
    func startLive()
    /// Ends the review without a message. Applied fixes stay in the field.
    func cancel()
}
