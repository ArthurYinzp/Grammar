import GrammarChecks
import SwiftUI

/// The list beside a paragraph: what can be done with it, grouped. Without a remote model (Ollama or DeepSeek)
/// every row is off and the footer leads to Settings › Models.
struct ParagraphActionMenu: View {
    let registry: ParagraphActionRegistry
    let selected: Int
    let enabled: Bool
    var provider: String = "DeepSeek"
    var run: (any ParagraphAction) -> Void = { _ in }
    var configureModel: () -> Void = {}

    private var selectedID: String? {
        registry.actions.indices.contains(selected) ? registry.actions[selected].id : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ParagraphActionGroup.allCases, id: \.self) { group in
                let items = registry.actions(in: group)
                if !items.isEmpty {
                    Text(group.title)
                        .font(DS.Font.pill)
                        .foregroundStyle(DS.textSecondary)
                        .padding(EdgeInsets(top: group == .check ? 2 : 8, leading: 10, bottom: 2, trailing: 10))
                    ForEach(items, id: \.id) { a in
                        Row(action: a, selected: enabled && selectedID == a.id) { run(a) }
                            .disabled(!enabled)
                    }
                }
            }
            DSSeparator().padding(.vertical, 6)
            if enabled {
                PrivacyLine(text: String(localized: "Sent to \(provider) when you choose"), symbol: "cloud")
                    .padding(.horizontal, 10)
            } else {
                Button("Configure Ollama or DeepSeek…", action: configureModel).buttonStyle(.dsLinkStrong)
                    .padding(.horizontal, 4)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
        .frame(width: 280, alignment: .leading)
    }

    private struct Row: View {
        let action: any ParagraphAction
        let selected: Bool
        let run: () -> Void
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button(action: run) {
                HStack(spacing: 10) {
                    Image(systemName: action.symbol).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DS.brand).frame(width: 18).accessibilityHidden(true)
                    Text(action.title).font(DS.Font.body).foregroundStyle(DS.text)
                    Spacer(minLength: 0)
                    if selected { Kbd("⏎") }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                    .fill(isEnabled && (selected || hovering) ? DS.control : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
