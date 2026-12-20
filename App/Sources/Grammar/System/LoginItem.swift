import Foundation
import ServiceManagement

/// Launch at login through `SMAppService` (design_code.md §8.1).
@MainActor
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an error message, or nil.
    static func set(_ on: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            Log.write("launch at login: \(on ? "register" : "unregister") failed: \(error.localizedDescription)")
            guard service.status == .requiresApproval else {
                return String(localized: "Couldn't change Launch at login: \(error.localizedDescription)")
            }
        }
        guard service.status == .requiresApproval else { return nil }
        SMAppService.openSystemSettingsLoginItems()
        return String(localized: "Allow Grammar in System Settings › Login Items")
    }
}
