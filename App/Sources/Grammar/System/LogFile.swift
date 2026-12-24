import Foundation

/// The log on disk. Lines are written and old ones dropped on one background queue, so nothing that logs (the main
/// thread, the key guard's threads) waits for the disk.
final class LogFile: @unchecked Sendable {
    /// Lines older than this are dropped: at launch, and at most once a day while Grammar runs.
    static let keptDays = 7

    let url: URL
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "com.arthuryin.grammar.log", qos: .utility)
    /// Both used on `queue` only.
    private let formatter = ISO8601DateFormatter()
    private var trimmedAt: Date?

    init(url: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.now = now
    }

    func append(_ message: String) {
        let date = now()
        queue.async { [self] in
            dropOldLinesIfDue(date)
            let data = Data("\(formatter.string(from: date)) \(message)\n".utf8)
            if let file = try? FileHandle(forWritingTo: url) {
                defer { try? file.close() }
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: data)
            } else if !FileManager.default.fileExists(atPath: url.path) {
                try? data.write(to: url)
            }
        }
    }

    /// Drops lines older than `keptDays`, unless that was done within the last day.
    func dropOldLines() {
        let date = now()
        queue.async { [self] in dropOldLinesIfDue(date) }
    }

    /// Waits until everything logged so far is in the file (before quitting or opening it).
    func flush() { queue.sync {} }

    private func dropOldLinesIfDue(_ date: Date) {
        // `abs`: a clock set back must not stop this for good.
        if let trimmedAt, abs(date.timeIntervalSince(trimmedAt)) < 86_400 { return }
        trimmedAt = date
        guard let data = try? Data(contentsOf: url) else { return }
        let cutoff = formatter.string(from: date.addingTimeInterval(-Double(Self.keptDays) * 86_400))
        let kept = Self.recentLines(of: data, since: cutoff)
        if kept.count < data.count { try? kept.write(to: url, options: .atomic) }
    }

    /// The lines of `data` stamped `cutoff` or later. A line without a stamp belongs to the one before it (a message
    /// with a line break); before the first stamp there is nothing to date it by, and it goes. Stamps have one fixed
    /// format in UTC, so comparing their bytes compares the times.
    static func recentLines(of data: Data, since cutoff: String) -> Data {
        let limit = Array(cutoff.utf8)
        var kept = Data()
        var keeping = false
        for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            if let stamp = stamp(of: line) { keeping = !stamp.lexicographicallyPrecedes(limit) }
            guard keeping else { continue }
            kept.append(line)
            kept.append(UInt8(ascii: "\n"))
        }
        return kept
    }

    /// The first 20 bytes when they read like "2026-12-24T17:38:17Z" and a space or the line's end follows.
    private static func stamp(of line: Data) -> Data? {
        let shape = Array("0000-00-00T00:00:00Z".utf8), digit = UInt8(ascii: "0")
        guard line.count >= shape.count else { return nil }
        let head = line.prefix(shape.count)
        for (byte, expected) in zip(head, shape) {
            guard expected == digit ? (48...57).contains(byte) : byte == expected else { return nil }
        }
        guard line.count == shape.count || line[line.startIndex + shape.count] == UInt8(ascii: " ") else { return nil }
        return head
    }
}
