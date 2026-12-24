import Foundation
@testable import Grammar
import GrammarCore
import Testing

@MainActor
struct ModelControllerTests {
    /// Apple Intelligence turned on or off in System Settings is noticed when another app comes to the front.
    @Test func appSwitchNoticesAppleIntelligence() {
        let suite = "GrammarModelControllerTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var state = AppleModelAvailability.available
        var asked = 0
        let models = ModelController(settings: AppSettings(defaults: defaults), availability: { asked += 1; return state })
        var changes = 0, ready = 0
        models.onChange = { changes += 1 }
        models.onReady = { ready += 1 }
        let start = Date()

        models.appActivated(now: start)
        #expect(asked == 2 && changes == 0 && ready == 0)

        state = .notEnabled
        models.appActivated(now: start + 0.5)  // too soon to ask again
        #expect(asked == 2 && models.usingApple)
        models.appActivated(now: start + 2)
        #expect(!models.isUsable && changes == 1 && ready == 0)

        state = .available
        models.appActivated(now: start + 4)
        #expect(models.usingApple && changes == 2 && ready == 1)
    }
}
