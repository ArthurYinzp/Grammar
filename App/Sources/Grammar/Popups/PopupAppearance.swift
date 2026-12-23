import Foundation
import GrammarCore

extension AppSettings {
    /// Applies appearance and popup-key settings to process-wide UI tokens. Called by the live app
    /// (`AppDelegate`) rather than `init`, so isolated test/preview `AppSettings(defaults:)` instances never
    /// mutate global UI state.
    func applyAppearanceGlobals(notifyUnderline: Bool = false) {
        PopupKeyMap.current = popupKeys
        KeyGuard.shared.keyMap = popupKeys
        DS.tone = colorTone
        DS.popupOpacity = popupOpacity
        PopupLook.shared.opacity = popupOpacity
        DS.underlineCurve = underlineCurve
        if notifyUnderline {
            NotificationCenter.default.post(name: .underlineLookChanged, object: nil)
        }
    }
}
