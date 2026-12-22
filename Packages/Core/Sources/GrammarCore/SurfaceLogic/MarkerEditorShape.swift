import Foundation

/// Which element is the editing root of a web editor that WebKit shows with no text field, judged from the caret's
/// parent chain.
///
/// Safari 27.2 with a Lexical editor in a cross-origin frame (probed 2026-12-04, Proton Docs): the focused element is
/// the frame's read-only `AXWebArea`, the editor's root is a plain `AXGroup` with no value, and every paragraph is an
/// `AXGroup` carrying Lexical's block classes (`Lexical__paragraph`, `Lexical__ltr`) around `AXStaticText` leaves:
///
///     AXStaticText → AXGroup .Lexical__paragraph → AXGroup .docs-editor-root → AXGroup → AXWebArea
///
/// The root is the parent of the outermost element with a `Lexical__` class below the nearest web area (a list item
/// sits inside its list, both with Lexical classes, so the outermost one is the block). Nil when the chain has no web
/// area, no Lexical block, or the block's parent is the web area itself or isn't a group.
public enum MarkerEditorShape {
    public struct Node: Equatable, Sendable {
        public let role: String
        public let classes: [String]

        public init(role: String, classes: [String]) {
            self.role = role
            self.classes = classes
        }
    }

    public static let webAreaRole = "AXWebArea"
    public static let blockClassPrefix = "Lexical__"

    /// The index in `chain` (the caret's element first, then its parents) of the editing root, or nil.
    public static func rootIndex(in chain: [Node]) -> Int? {
        guard let web = chain.firstIndex(where: { $0.role == webAreaRole }) else { return nil }
        guard let outer = chain[..<web].lastIndex(where: isBlock) else { return nil }
        let root = outer + 1
        guard root < web, chain[root].role == "AXGroup" else { return nil }
        return root
    }

    static func isBlock(_ node: Node) -> Bool {
        node.classes.contains { $0.hasPrefix(blockClassPrefix) }
    }
}
