import AppKit
import ApplicationServices
import Testing
@testable import Grammar

/// Following an app that can't answer yet. No permission needed: the system calls are fakes.
@MainActor
struct FocusTrackerTests {
    /// The subscriptions to focus changes, and what each one is answered.
    private final class FakeSystem {
        var answers: [AXError]
        private(set) var asked = 0

        init(_ answers: [AXError]) { self.answers = answers }

        func subscribe(_ name: String) -> AXError {
            guard name == kAXFocusedUIElementChangedNotification else { return .success }
            asked += 1
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
    }

    private func tracker(_ fake: FakeSystem) throws -> FocusTracker {
        // Any other running app will do: its process id is all that is used.
        let app = try #require(NSWorkspace.shared.runningApplications.first { $0.processIdentifier > 0 && $0.processIdentifier != getpid() })
        return FocusTracker(system: .init(isTrusted: { true }, frontmostApp: { app }, subscribe: { _, _, name, _ in fake.subscribe(name) }))
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// An app comes to the front before it has finished launching, and answers "can't complete" until it has.
    @Test func keepsTryingWhileAnAppIsLaunching() async throws {
        let fake = FakeSystem([.cannotComplete, .cannotComplete, .success])
        let t = try tracker(fake)
        t.start()
        #expect(fake.asked == 1)
        try await wait { fake.asked >= 3 }
        #expect(fake.asked == 3)
        try await Task.sleep(for: .seconds(1.2))
        #expect(fake.asked == 3, "subscribed: no more tries")
        t.stop()
    }

    @Test func stopsTryingWhenTheAppIsLeft() async throws {
        let fake = FakeSystem([.cannotComplete])
        let t = try tracker(fake)
        t.start()
        t.stop()
        try await Task.sleep(for: .seconds(0.8))
        #expect(fake.asked == 1)
    }
}
