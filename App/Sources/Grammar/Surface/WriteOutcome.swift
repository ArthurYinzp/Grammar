/// Typed outcome of a verified replacement in a field or surface (`AX.replace` / `TextSurface.replace`).
enum WriteOutcome: Equatable, Sendable {
    /// The edit was written and verified in the field.
    case written
    /// The app could not select the range while the field remained focused and provably unchanged (skippable in Apply All).
    case untouchedSelectionFailed
    /// Focus left the field while it remained unchanged (Apply All must stop rather than skip).
    case untouchedFocusLost
    /// The field's text changed before writing (or no longer held `expected`/`original`).
    case textChanged
    /// Neither ⌘V nor the app's Paste menu item reached the field (e.g. clipboard manager intercepting ⌘V).
    case pasteBlocked
    /// Any other failed write (field unreadable, post-write mismatch, etc.).
    case failed

    var isWritten: Bool { self == .written }
    var isUntouchedSelectionFailure: Bool { self == .untouchedSelectionFailed }
}
