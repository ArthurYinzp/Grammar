import GrammarChecks

/// What the paragraph popup shows: the action list, or how the chosen action went.
enum ParagraphPopupFace: Equatable {
    case menu(selected: Int)
    case running
    /// `retry`: asking again may help.
    case failed(String, retry: Bool = true)
    case result(ParagraphActionResult, version: Int)
}
