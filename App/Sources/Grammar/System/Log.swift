import Foundation

/// Local diagnostics log: ~/Library/Logs/Grammar/grammar.log (never leaves the Mac). Written only while
/// Settings › Privacy › Logs is on (default off).
enum Log {
    /// The switches in `UserDefaults` (written by `AppSettings`), read here straight from `.standard` on any thread.
    enum Key {
        static let enabled = "logEnabled"
        static let snippets = "logSnippets"
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }
    static var snippetsEnabled: Bool { UserDefaults.standard.bool(forKey: Key.snippets) }

    static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Grammar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("grammar.log")
    }()

    private static let writeLock = NSLock()
    /// Reused under `writeLock` to avoid allocating a formatter on every log line.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    static func write(_ line: @autoclosure () -> String) {
        guard enabled else { return }
        // Evaluate `line()` outside `writeLock` so AX IPC or nested logging inside an autoclosure can never
        // deadlock or block `KeyGuard`'s tap/watchdog threads.
        let message = line()
        // Several threads log (the key guard's watchdog and tap threads): one writer at a time, or lines overwrite each other.
        writeLock.lock()
        defer { writeLock.unlock() }
        let stamp = formatter.string(from: Date())
        let data = Data("\(stamp) \(message)\n".utf8)
        if let fh = try? FileHandle(forWritingTo: url) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// "old" → "new" for a written edit: each side cut to 40 characters (a grouped write spans a sentence or
    /// more). With snippets off (the default), only the lengths.
    static func pair(_ old: String, _ new: String) -> String {
        guard snippetsEnabled else {
            return "(\(old.utf16.count) → \(new.utf16.count) chars)"
        }
        func cut(_ s: String) -> String { (s.count > 40 ? String(s.prefix(40)) + "…" : s).debugDescription }
        return "\(cut(old)) → \(cut(new))"
    }

    /// Up to 40 UTF-16 units either side of `range`, for debugging without logging whole documents. With
    /// Settings › Privacy › "Short text snippets in logs" off, only the length.
    static func snippet(_ s: String, around range: NSRange) -> String {
        let ns = s as NSString
        guard snippetsEnabled else {
            return "(len \(ns.length))"
        }
        let lo = max(0, min(range.location, ns.length) - 40)
        let hi = min(ns.length, NSMaxRange(range) + 40)
        return ns.substring(with: NSRange(location: lo, length: hi - lo)).debugDescription + " (len \(ns.length))"
    }
}
