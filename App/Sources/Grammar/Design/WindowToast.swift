import SwiftUI

/// A message at the bottom of one of the app's own windows (Settings, Welcome).
struct WindowToast: Equatable {
    var kind: MessageKind
    var title: String
    var id = UUID()
}

/// Shows one `WindowToast` at a time and takes it away again after `duration`.
@MainActor
final class WindowToastTimer {
    private let duration: TimeInterval
    private var hide: DispatchWorkItem?

    init(duration: TimeInterval) { self.duration = duration }

    deinit { hide?.cancel() }

    /// `set` stores the toast (nil: gone) where the window's view reads it.
    func show(_ kind: MessageKind, _ title: String, set: @escaping (WindowToast?) -> Void) {
        withAnimation(DS.Motion.popIn) { set(WindowToast(kind: kind, title: title)) }
        hide?.cancel()
        let work = DispatchWorkItem { withAnimation(DS.Motion.fade) { set(nil) } }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
