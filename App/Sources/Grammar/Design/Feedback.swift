import SwiftUI

// One pattern per situation, used by every window and popup (CLAUDE.md, "Interface rules").

/// What Grammar can do, with the one name and symbol each function has everywhere: menu, popups, panel, Settings.
enum Feature: CaseIterable {
    case check, rewrite, aiRate, document, snippets, skills

    var title: String {
        switch self {
        case .check: String(localized: "Check text")
        case .rewrite: String(localized: "Paragraph actions")
        case .aiRate: String(localized: "AI rate")
        case .document: String(localized: "Document panel")
        case .snippets: String(localized: "Expand snippet")
        case .skills: String(localized: "Skills")
        }
    }

    var symbol: String {
        switch self {
        case .check: "text.badge.checkmark"
        case .rewrite: "sparkles"
        case .aiRate: "waveform.badge.magnifyingglass"
        case .document: "doc.text.magnifyingglass"
        case .snippets: "text.append"
        case .skills: "puzzlepiece.extension"
        }
    }
}

/// The state of something the user started, or why it can't run: one short line, with at most one button.
struct StatusLine: View {
    enum Kind {
        /// Spinner and a verb: "Checking…".
        case working
        case done
        /// Nothing found, or nothing to show yet.
        case empty
        case error
        /// Something to know before going on.
        case warning
        /// A key, a permission or a model is missing.
        case setup
    }

    let kind: Kind
    let text: String
    var font = DS.Font.body
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            HStack(spacing: 7) {
                mark
                Text(text)
                    .font(font)
                    .foregroundStyle(kind == .done ? DS.text : DS.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.dsLinkStrong)
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch kind {
        case .working: DSSpinner()
        case .done: symbol("checkmark.circle.fill", DS.ok)
        case .empty: EmptyView()
        case .error: symbol("exclamationmark.triangle.fill", DS.catSpelling)
        case .warning: symbol("exclamationmark.triangle.fill", DS.catPunctuation)
        case .setup: symbol("key.fill", DS.catPunctuation)
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(font).foregroundStyle(color).accessibilityHidden(true)
    }
}

/// The last line of a popup or panel: where the text is handled. A lock on this Mac, a cloud when it is sent away, a
/// key with a button when DeepSeek is needed and has none.
struct DestinationLine: View {
    enum Destination: Equatable {
        case thisMac
        case sends(String)
        case needsKey
    }

    let destination: Destination
    var openModels: () -> Void = {}

    var body: some View {
        switch destination {
        case .thisMac: PrivacyLine(text: String(localized: "On this Mac"))
        case .sends(let text): PrivacyLine(text: text, symbol: "cloud")
        case .needsKey:
            StatusLine(kind: .setup, text: String(localized: "Needs a DeepSeek key"), font: DS.Font.caption,
                       actionTitle: String(localized: "Open Models"), action: openModels)
        }
    }

    /// For what the user starts with a click.
    static func whenRun(_ provider: String) -> String { String(localized: "Sends text to \(provider) when run") }
}

extension View {
    /// An explanation that isn't on screen: the tooltip, and VoiceOver's hint.
    @ViewBuilder func explained(_ text: String?) -> some View {
        if let text, !text.isEmpty { help(text).accessibilityHint(text) } else { self }
    }
}
