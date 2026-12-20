import AppKit

/// Waits for focus to settle on a surface whose app reports something else for a moment (`TextSurface.focusGrace`).
@MainActor
enum FocusGrace {
    /// Looks at the app's focus every 0.2 s for up to `surface.focusGrace`, and reports as soon as it is on the
    /// surface (`back`) or on another editable text area, else at the end. Cancel the returned item to stop.
    static func wait(surface: TextSurface, pid: pid_t, holding: @escaping () -> Bool = { false },
                     done: @escaping (_ back: Bool, _ now: AXUIElement?) -> Void) -> DispatchWorkItem {
        var deadline = Date().addingTimeInterval(surface.focusGrace)
        var work: DispatchWorkItem!
        work = DispatchWorkItem {
            let now = AX.focusedElement(pid: pid)
            if let now, surface.owns(now) { done(true, now); return }
            if let now, AX.isEditableTextArea(now) { done(false, now); return }
            if holding() { deadline = Date().addingTimeInterval(surface.focusGrace) }
            if Date() >= deadline { done(false, now); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        return work
    }
}
