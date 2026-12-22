import AppKit
import ApplicationServices

/// Thread-safe ring buffer of `AXUIElement`s compared by `CFEqual` (replaces duplicated per-feature caches).
final class AXElementRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var elements: [AXUIElement] = []

    init(capacity: Int = 32, cleanupKey: String? = nil) {
        self.capacity = max(1, capacity)
        if let cleanupKey {
            SurfaceProcessCleanup.register(cleanupKey) { [weak self] pid in
                self?.remove(pid: pid)
            }
        }
    }

    func contains(_ el: AXUIElement) -> Bool {
        lock.withLock { elements.contains { CFEqual($0, el) } }
    }

    func add(_ el: AXUIElement) {
        lock.withLock {
            guard !elements.contains(where: { CFEqual($0, el) }) else { return }
            elements.append(el)
            if elements.count > capacity {
                elements.removeFirst(elements.count - capacity)
            }
        }
    }

    func remove(pid: pid_t) {
        lock.withLock {
            elements.removeAll { Self.pid(of: $0) == pid }
        }
    }

    func removeAll() {
        lock.withLock { elements.removeAll() }
    }

    static func pid(of el: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(el, &pid) == .success ? pid : nil
    }
}

/// Single shared `didTerminateApplicationNotification` fan-out for all PID-keyed caches in `Surface/`.
enum SurfaceProcessCleanup {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var observer: NSObjectProtocol?
    nonisolated(unsafe) private static var handlers: [String: (pid_t) -> Void] = [:]

    /// Registers a named cleanup closure invoked when any app terminates. Calling again with the same `key` is a no-op.
    static func register(_ key: String, handler: @escaping (pid_t) -> Void) {
        let shouldInstall: Bool = lock.withLock {
            if handlers[key] != nil { return false }
            handlers[key] = handler
            return observer == nil
        }
        guard shouldInstall else { return }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let currentHandlers = lock.withLock { Array(handlers.values) }
            for handle in currentHandlers { handle(pid) }
        }
        lock.withLock {
            if observer == nil {
                observer = token
            } else {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
            }
        }
    }
}

/// Shared text-bounds geometry algorithms used by both `AX` and `MarkerEditorSurface`.
enum AXGeometry {
    /// One screen rect per line for `range` of `text`. A wrapping range returns one tall rect, so it is split by
    /// composed character sequence and grouped by line.
    static func lineRects(for range: NSRange, in text: String, bounds: (NSRange) -> CGRect?) -> [CGRect]? {
        let ns = text as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length, let whole = bounds(range) else { return nil }
        let first = ns.rangeOfComposedCharacterSequence(at: range.location)
        guard let f = bounds(first), whole.height > f.height * 1.5 else { return [whole] }
        var lines: [CGRect] = []
        var i = range.location
        while i < NSMaxRange(range) {
            let c = ns.rangeOfComposedCharacterSequence(at: i)
            i = NSMaxRange(c)
            if ns.substring(with: c).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let r = bounds(c) else { continue }
            if let last = lines.last, abs(last.midY - r.midY) < min(last.height, r.height) / 2 {
                lines[lines.count - 1] = last.union(r)
            } else {
                lines.append(r)
            }
        }
        return lines.isEmpty ? [whole] : lines
    }

    /// True when two different letters in `visible` (or `text`) resolve to two different non-empty rects.
    static func hasTextBounds(in text: String, visible: NSRange?, bounds: (NSRange) -> CGRect?) -> Bool {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var search = visible.map { NSIntersectionRange($0, all) } ?? all
        if ns.rangeOfCharacter(from: .letters, range: search).location == NSNotFound { search = all }
        let f = ns.rangeOfCharacter(from: .letters, range: search)
        guard f.location != NSNotFound else { return false }
        let first = ns.rangeOfComposedCharacterSequence(at: f.location)
        let last = ns.rangeOfComposedCharacterSequence(
            at: ns.rangeOfCharacter(from: .letters, options: .backwards, range: search).location)
        guard let a = bounds(first) else { return false }
        guard last != first else { return true }
        guard let b = bounds(last) else { return false }
        return a != b
    }
}
