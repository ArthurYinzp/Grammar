import AppKit
import ApplicationServices

/// Picks the surface for a focused element: the first strategy that recognises the tree around it, else the
/// element by itself (`SingleFieldSurface`), which is how every app worked before.
enum SurfaceResolver {
    /// Tried in order. `MarkerEditorStrategy` comes last: it only takes a read-only web area.
    static let strategies: [SurfaceStrategy] = [MirrorStrategy(), SiblingParagraphsStrategy(), NestedBlocksStrategy(),
                                                GeckoBlocksStrategy(), MonacoStrategy(), MarkerEditorStrategy()]

    static func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface {
        resolve(for: focused, pid: pid).surface
    }

    static func resolve(for focused: AXUIElement, pid: pid_t) -> (name: String, surface: TextSurface) {
        for s in strategies {
            if let surface = s.surface(for: focused, pid: pid) { return (s.name, surface) }
        }
        return ("single field", SingleFieldSurface(focused))
    }

    /// True when `el` is either a standard editable text area or a read-only marker-backed web editor
    /// (`MarkerEditorStrategy`, e.g. Proton Docs / Lexical on Safari 27).
    static func isCheckableElement(_ el: AXUIElement) -> Bool {
        if AX.isEditableTextArea(el) { return true }
        return MarkerEditorStrategy.canRecognize(el)
    }
}
