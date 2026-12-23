import AppKit
import ApplicationServices

/// Monaco code editors (VS Code and its forks, vscode.dev). The editor keeps the whole text (with screen reader
/// support on, `AXError2.editorHidesText`) in a hidden input area whose frame is one line tall at the caret, while
/// the drawn lines are hidden from Accessibility. The input's text leaf still gives each range a rect where the
/// editor draws it (word wrap off), so the field is measured as usual and only the clip is the editor's viewport
/// (`overflow-guard`), not the one-line frame that left only the caret line underlined. Probed 2026-11-22, VS Code
/// 1.106: leaf rects matched the drawn lines across the whole visible editor. Selections go by index and are proven
/// by the editor's echo (`EchoSelectionFields`): text markers select the right text in Chromium, which the editor
/// then moves, so a paste landed beside the fix.
struct MonacoStrategy: SurfaceStrategy {
    var name: String { "code editor" }

    func surface(for focused: AXUIElement, pid: pid_t) -> TextSurface? {
        guard AX.isMonacoInput(focused) else { return nil }
        var cur = focused
        for _ in 0..<4 {
            guard let parent = AX.element(cur, kAXParentAttribute) else { break }
            if AX.domClasses(parent).contains("overflow-guard") {
                // Only record echo selection once the Monaco container is confirmed.
                EchoSelectionFields.add(focused)
                return SingleFieldSurface(focused, clip: parent)
            }
            cur = parent
        }
        return nil
    }
}
