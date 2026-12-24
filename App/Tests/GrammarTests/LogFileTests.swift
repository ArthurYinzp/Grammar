import Foundation
@testable import Grammar
import Testing

struct LogFileTests {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_798_133_897) }  // 2026-12-24T17:38:17Z
    private let clock = Clock()
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("grammar-log-\(UUID().uuidString).log")

    private func file() -> LogFile { LogFile(url: url, now: { [clock] in clock.now }) }
    private func read() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    private func cleanUp() { try? FileManager.default.removeItem(at: url) }

    @Test func keepsTheLastSevenDays() throws {
        defer { cleanUp() }
        try """
        no stamp, nothing to date it by
        2026-12-10T08:00:00Z old
        its second line
        2026-12-17T17:38:16Z a second too old
        2026-12-17T17:38:17Z exactly a week
        a message with a line break — “é”

        2026-99 not a stamp
        2026-12-24T17:00:00Z today
        """.write(to: url, atomically: true, encoding: .utf8)
        let log = file()
        log.dropOldLines()
        log.flush()
        #expect(read() == """
        2026-12-17T17:38:17Z exactly a week
        a message with a line break — “é”
        2026-99 not a stamp
        2026-12-24T17:00:00Z today

        """)
    }

    @Test func dropsAtMostOnceADay() {
        defer { cleanUp() }
        let log = file()
        log.append("first")
        clock.now += 8 * 86_400 - 3600
        log.append("second")   // due: the first line goes
        clock.now += 23 * 3600
        log.append("third")
        log.flush()
        #expect(read() == "2027-01-01T16:38:17Z second\n2027-01-02T15:38:17Z third\n")
        clock.now += 7 * 86_400 + 1
        log.dropOldLines()
        log.flush()
        #expect(read().isEmpty)
    }

    @Test func aMissingFileAndBytesThatAreNotText() throws {
        defer { cleanUp() }
        let log = file()
        log.dropOldLines()
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try Data([0xFF, 0xFE, 0x0A, 0x00, 0x0A]).write(to: url)
        let next = file()
        next.append("hello")
        next.flush()
        #expect(read() == "2026-12-24T17:38:17Z hello\n")
    }

    @Test func manyThreadsLoseNoLine() async {
        defer { cleanUp() }
        let log = file()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<200 { group.addTask { log.append("line \(i)") } }
        }
        log.flush()
        #expect(Set(read().split(separator: "\n")).count == 200)
    }
}
