import AppKit
import SwiftUI

/// Settings panes (design_code.md §8), in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, writing, skills, models, apps, shortcuts, privacy, about
    #if DEBUG
    case debug
    #endif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .appearance: String(localized: "Appearance")
        case .writing: String(localized: "Writing")
        case .skills: String(localized: "Skills")
        case .models: String(localized: "Models")
        case .apps: String(localized: "Apps")
        case .shortcuts: String(localized: "Shortcuts")
        case .privacy: String(localized: "Privacy")
        case .about: String(localized: "About")
        #if DEBUG
        case .debug: "Debug"
        #endif
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .writing: "textformat"
        case .skills: "puzzlepiece.extension"
        case .models: "cpu"
        case .apps: "macwindow"
        case .shortcuts: "keyboard"
        case .privacy: "lock.shield"
        case .about: "info.circle"
        #if DEBUG
        case .debug: "ladybug"
        #endif
        }
    }

    /// Sidebar icon square color (§8 table).
    var color: Color {
        let rgb: UInt32
        switch self {
        case .general: rgb = 0x8E8E93
        case .appearance: rgb = 0x5E5CE6
        case .writing: rgb = 0x0A84FF
        case .skills: rgb = 0x00AFA8
        case .models: rgb = 0xAF52DE
        case .apps: rgb = 0xFF9F0A
        case .shortcuts: rgb = 0xFF375F
        case .privacy: rgb = 0x30B850
        case .about: rgb = 0x636366
        #if DEBUG
        case .debug: rgb = 0xFF453A
        #endif
        }
        return Color(nsColor: .hex(rgb))
    }

    /// Row labels on the pane, for the sidebar search (localized, so the search matches what the pane shows).
    var searchTerms: [String] {
        return searchKeys.map { String(localized: $0) }
    }

    private var searchKeys: [String.LocalizationValue] {
        switch self {
        case .general:
            ["Correction popup", "Glass card", "Anchored bubble", "Island", "Apply keys", "Launch at login",
             "Show in menu bar", "Underline mistakes as I type", "Bar beside the paragraph", "Updates",
             "Check for updates automatically", "Install updates automatically"]
        case .appearance: ["Color tone", "Colors", "Vivid", "Eased", "Muted", "Dusty", "Preview", "Opacity",
                           "Transparency", "Transparent", "Solid", "Glass", "Underline", "Wave", "Wavy", "Curvy", "Flat"]
        case .writing:
            ["English variant", "US", "UK", "Check for", "Spelling", "Grammar", "Full", "Wording suggestions", "Improve", "My English level", "Casual mode in chat apps",
             "Protect names, code and links", "Oxford comma", "Serial comma", "Explain each fix",
             "Email report", "Writing reports", "Readability", "Citations", "Style guide", "Clarity", "Academic style",
             "Fluency", "Tone", "AI-style wording", "Personal dictionary", "Snippets", "Muted", "Ignored", "Restore"]
        case .skills:
            ["Skills", "Rules", "Template", "Regex", "Phrase", "Term", "Custom checks", "Reload", "JSON",
             "Inclusive language", "Plain language", "Edit rule"]
        case .models: ["Model", "Apple Intelligence", "Built in", "Dual mode", "Cloud", "API key", "BYOK", "DeepSeek",
                       "Balance", "Top up", "Complex grammar", "Long sentences"]
        case .apps: ["Check text in", "Casual", "Manual", "Off", "Add app", "Skipped by default", "Skip", "Terminal",
                     "Code editor", "IDE", "Password manager", "Remote desktop", "Code", "Password fields"]
        case .shortcuts: ["Global", "Check text", "Document panel", "Paragraph actions", "Expand snippet",
                          "Apply all fixes", "Apply this fix", "Skip", "Ignore", "Previous / next fix", "Close",
                          "Hotkey", "Keyboard shortcut", "Keyboard", "Restore defaults"]
        case .privacy: ["Text sent to the internet", "Text sent off this Mac", "DeepSeek", "Logs", "Diagnostics",
                        "Short text snippets in logs", "Crossref", "OpenAlex"]
        case .about: ["About", "Version", "Changelog", "Release notes", "Welcome guide", "Licence", "License",
                      "GPL", "Meboki", "Report an issue", "GitHub"]
        #if DEBUG
        case .debug: ["Debug", "Onboarding"]
        #endif
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return ([title] + searchTerms).contains { $0.localizedCaseInsensitiveContains(q) }
    }
}
