import SwiftUI

/// "…" on the card and the bubble: the ways to stop suggestions like this one. Nothing when none applies.
struct SuppressMenu: View {
    let state: CardState
    let actions: CardActions
    let iconSize: CGFloat

    var body: some View {
        if state.canMuteRule || state.muteAppName != nil || state.dictionaryWord != nil {
            Menu {
                if let word = state.dictionaryWord {
                    Button("Add “\(word)” to dictionary") { actions.addToDictionary() }
                }
                if state.canMuteRule {
                    Button("Turn off this rule") { actions.muteRule() }
                }
                if let appName = state.muteAppName {
                    Button("Mute \(state.category.title) in \(appName)") { actions.muteCategory() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: iconSize))
                    .foregroundStyle(DS.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
        }
    }
}
