/// Kinds of fields that ignore the Accessibility write and only take a paste (Slack's composer: it reports
/// `AXSelectedText` as set and leaves the text as it was). The first write into such a field gives the
/// Accessibility write a brief moment to show up, then pastes; once that happened, later writes into a field of
/// the same kind in the same process paste at once,
/// in every later review, until the app or Grammar quits.
///
/// A kind is the process, the field's role and its DOM classes (web editors), so one editor in a browser that
/// refuses the write doesn't send every other field of that browser down the paste path. Pure state; the app
/// builds the keys from the Accessibility tree. The last `capacity` kinds are kept.
public struct PasteOnlyFields: Sendable {
    public struct Kind: Hashable, Sendable {
        public let pid: Int32
        public let role: String
        /// The field's DOM classes, sorted and joined; empty for native fields.
        public let classes: String

        public init(pid: Int32, role: String, classes: [String]) {
            self.pid = pid
            self.role = role
            self.classes = classes.sorted().joined(separator: " ")
        }
    }

    public static let capacity = 64

    private var kinds: [Kind] = []

    public init() {}

    public func contains(_ kind: Kind) -> Bool { kinds.contains(kind) }

    /// After one write: whether the Accessibility write was really tried (the range was selected and
    /// `AXSelectedText` set, whatever the app answered), whether the field still held its old text after the wait,
    /// and whether the paste that followed showed up. Returns true when this write taught that the kind takes
    /// pastes only.
    @discardableResult
    public mutating func record(_ kind: Kind, triedAccessibility: Bool, fieldUnchanged: Bool, pasted: Bool) -> Bool {
        guard triedAccessibility, fieldUnchanged, pasted, !contains(kind) else { return false }
        kinds.append(kind)
        if kinds.count > Self.capacity { kinds.removeFirst(kinds.count - Self.capacity) }
        return true
    }

    /// A paste into a learned kind didn't show up: try the Accessibility write again next time.
    public mutating func forget(_ kind: Kind) {
        kinds.removeAll { $0 == kind }
    }

    /// The process quit (its pid can come back for another app).
    public mutating func forget(pid: Int32) {
        kinds.removeAll { $0.pid == pid }
    }
}
