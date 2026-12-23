import GrammarChecks

/// What the paragraph popup shows: the action list, or how the chosen action went.
enum ParagraphPopupFace: Equatable {
    case menu(selected: Int)
    case running
    case failed(String)
    case result(ParagraphActionResult, version: Int)
}
