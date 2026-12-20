import Foundation

/// Which focused element is a document canvas that hides its text until an assistive app asks for it. A pure rule on an
/// abstract tree, used by `CanvasWake`.
///
/// - Pages (probed 2026-11-23): the focus is the canvas's `AXScrollArea`, whose children are all scroll bars.
/// - Microsoft Word 16.115 (probed 2026-12-15): the focus is an `AXSplitGroup` › `AXGroup` › `AXScrollArea` that holds an
///   `AXLayoutArea` with no children next to its scroll bars. Once asked, the layout area holds the pages' `AXTextArea`s
///   and one of them has focus.
public enum CanvasShape {
    public protocol Node {
        var role: String { get }
        var children: [Self] { get }
    }

    /// How far below a focused split group its scroll area may sit.
    static let depth = 3

    public static func isDormant<N: Node>(_ focused: N) -> Bool {
        switch focused.role {
        case "AXScrollArea":
            let kids = focused.children
            return !kids.isEmpty && kids.allSatisfy { $0.role == "AXScrollBar" }
        case "AXSplitGroup":
            return holdsEmptyLayout(focused, depth: depth)
        default:
            return false
        }
    }

    private static func holdsEmptyLayout<N: Node>(_ n: N, depth: Int) -> Bool {
        guard depth > 0 else { return false }
        return n.children.prefix(12).contains { c in
            switch c.role {
            case "AXScrollArea":
                let layouts = c.children.filter { $0.role == "AXLayoutArea" }
                return !layouts.isEmpty && layouts.allSatisfy { $0.children.isEmpty }
            case "AXGroup", "AXSplitGroup":
                return holdsEmptyLayout(c, depth: depth - 1)
            default:
                return false
            }
        }
    }
}
