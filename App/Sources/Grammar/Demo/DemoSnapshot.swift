#if DEBUG
import AppKit

/// With `GRAMMAR_DEMO_SNAPSHOT=<file.png>` the demos draw their window into that file after a moment and quit. It
/// works while the screen is locked, where `screencapture` can't see windows (the glass blur isn't drawn).
@MainActor
enum DemoSnapshot {
    static func scheduleIfRequested(_ window: NSWindow?, after delay: TimeInterval = 1.2) {
        guard let path = ProcessInfo.processInfo.environment["GRAMMAR_DEMO_SNAPSHOT"], let window else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let view = window.contentView?.superview ?? window.contentView else { exit(2) }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("snapshot: bounds \(view.bounds) \(window.frame)"); exit(3) }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { exit(4) }
            try? png.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
    }
}

#endif
