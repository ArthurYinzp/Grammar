import AppKit
import ApplicationServices

/// Every rule in `Surface/` that names an app. Anything that can be recognised by the shape of the Accessibility tree
/// is a `SurfaceStrategy` instead; what is left here can't be told from the tree.
enum AppQuirks {
    // MARK: Browser engines

    private static let chromiumBundlePrefixes = [
        "com.google.Chrome", "org.chromium", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser", "com.vivaldi", "com.operasoftware",
    ]

    /// Gecko apps (Firefox and its forks, Thunderbird).
    private static let geckoBundlePrefixes = [
        "org.mozilla.", "app.zen-browser.", "io.gitlab.librewolf-community", "net.waterfox.", "one.ablaze.floorp",
    ]

    /// The app is built on Gecko (Firefox and its forks, Thunderbird).
    static func isGecko(pid: pid_t) -> Bool {
        guard let id = bundleID(pid) else { return false }
        return geckoBundlePrefixes.contains(where: { id.hasPrefix($0) })
    }

    static func isThunderbird(pid: pid_t) -> Bool {
        bundleID(pid)?.hasPrefix("org.mozilla.thunderbird") == true
    }

    /// Browsers that build their accessibility tree only once `AXEnhancedUserInterface` is set (`AX.prepare`).
    static func needsEnhancedUserInterface(_ id: String) -> Bool {
        (chromiumBundlePrefixes + geckoBundlePrefixes).contains(where: { id.hasPrefix($0) })
    }

    /// Safari or Safari Technology Preview, version 27 or later (Technology Preview always counts): see
    /// `WebKitParagraphBreaks`. Reads the app's Info.plist, so the caller remembers the answer.
    static func isSafari27OrLater(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier else { return false }
        if id == "com.apple.SafariTechnologyPreview" { return true }
        guard id == "com.apple.Safari", let url = app.bundleURL,
              let v = Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String,
              let major = Int(v.split(separator: ".").first ?? "") else { return false }
        return major >= 27
    }

    // MARK: Other apps

    /// LibreOffice, whose toolkit reports wrong heights with several displays (`VCLGeometry`).
    static func isVCL(pid: pid_t) -> Bool { bundleID(pid) == "org.libreoffice.script" }

    /// Apps whose prose fields report as single-line `AXTextField`s, with the `AXIdentifier`s that qualify (nil:
    /// any plain text field with no description). Messages: the Catalyst composer, which grows to several lines
    /// (its search box is an `AXSearchField`). Reminders: the title and notes of each reminder (the sidebar's
    /// list names are text fields too, but carry the list name as their description). 2026-11-20.
    private static let proseTextFields: [String: Set<String>?] = [
        "com.apple.MobileSMS": ["messageBodyField"],
        "com.apple.reminders": nil,
    ]

    /// `el`, a plain `AXTextField` of the app `pid`, holds prose there.
    static func isProseField(_ el: AXUIElement, pid: pid_t) -> Bool {
        guard let id = bundleID(pid), let rule = proseTextFields[id] else { return false }
        if let ids = rule { return AX.string(el, kAXIdentifierAttribute).map(ids.contains) ?? false }
        return (AX.string(el, kAXDescriptionAttribute) ?? "").isEmpty
    }

    private static func bundleID(_ pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }
}
