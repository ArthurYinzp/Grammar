import AppKit

/// Cancellable handle returned by `FocusGrace.wait`. Breaks the timer closure's self-reference on
/// completion or cancellation so the captured surface and AX elements are never leaked.
@MainActor
final class FocusGraceToken {
    private var work: DispatchWorkItem?
    private var cancelled = false
    private let surface: TextSurface
    private let pid: pid_t
    private var deadline: Date
    private let holding: () -> Bool
    private var done: ((_ back: Bool, _ now: AXUIElement?) -> Void)?

    init(surface: TextSurface, pid: pid_t, holding: @escaping () -> Bool,
         done: @escaping (_ back: Bool, _ now: AXUIElement?) -> Void) {
        self.surface = surface
        self.pid = pid
        self.deadline = Date().addingTimeInterval(surface.focusGrace)
        self.holding = holding
        self.done = done
        schedule()
    }

    func cancel() {
        cancelled = true
        work?.cancel()
        work = nil
        done = nil
    }

    private func schedule() {
        let item = DispatchWorkItem { [weak self] in
            self?.tick()
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    private func tick() {
        work = nil
        guard !cancelled else { return }
        let now = AX.focusedElement(pid: pid)
        if let now, surface.owns(now) { finish(back: true, now: now); return }
        if let now, SurfaceResolver.isCheckableElement(now) { finish(back: false, now: now); return }
        if holding() { deadline = Date().addingTimeInterval(surface.focusGrace) }
        if Date() >= deadline { finish(back: false, now: now); return }
        schedule()
    }

    private func finish(back: Bool, now: AXUIElement?) {
        let callback = done
        cancel()
        callback?(back, now)
    }
}

/// Waits for focus to settle on a surface whose app reports something else for a moment (`TextSurface.focusGrace`).
@MainActor
enum FocusGrace {
    /// Looks at the app's focus every 0.2 s for up to `surface.focusGrace`, and reports as soon as it is on the
    /// surface (`back`) or on another editable text area, else at the end. Cancel the returned token to stop.
    static func wait(surface: TextSurface, pid: pid_t, holding: @escaping () -> Bool = { false },
                     done: @escaping (_ back: Bool, _ now: AXUIElement?) -> Void) -> FocusGraceToken {
        FocusGraceToken(surface: surface, pid: pid, holding: holding, done: done)
    }
}
