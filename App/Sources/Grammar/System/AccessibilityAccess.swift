import AppKit

/// The Accessibility permission: asks for it and notices when it is given.
@MainActor
final class AccessibilityAccess {
    /// Access was just allowed.
    var onAllowed: (() -> Void)?

    private var timer: Timer?

    deinit {
        timer?.invalidate()
    }

    nonisolated static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    nonisolated static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The system prompt, and the page of System Settings where it is given.
    func request() {
        _ = Self.isTrusted(prompt: true)
        Self.openAccessibilitySettings()
        watch()
    }

    /// Polls the permission while it's off: System Settings tells no one when it changes. Access allowed at any time
    /// then takes effect at once. Stops once allowed; a check that finds it off again starts it again.
    func watch() {
        guard timer == nil, !Self.isTrusted(prompt: false) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    private func look() {
        guard Self.isTrusted(prompt: false) else { return }
        timer?.invalidate()
        timer = nil
        Log.write("accessibility: access allowed")
        onAllowed?()
    }
}
