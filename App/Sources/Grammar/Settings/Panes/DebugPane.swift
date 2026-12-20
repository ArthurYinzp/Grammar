#if DEBUG
import AppKit
import GrammarCore
import SwiftUI

/// Settings › Debug (DEBUG builds only): developer controls.
struct DebugPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroupHeader("Onboarding", first: true)
            SettingsGroup {
                SettingsRow("Reset onboarding") {
                    button("Reset") { settings.onboardingDone = false; model.showToast(.info, "Onboarding opens at the next launch") }
                    button("Reset + Open") { settings.onboardingDone = false; model.actions.showWelcome() }
                }
            }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.ds(.secondary, small: true))
    }
}

#endif
