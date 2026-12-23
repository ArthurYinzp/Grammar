import GrammarCore
import SwiftUI

/// An API key being typed in Settings › Models or the Welcome window, and what was wrong with the last one.
struct APIKeyDraft {
    var text = ""
    private(set) var error: String?

    var isBlank: Bool { key.isEmpty }
    private var key: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Checks the key's shape and hands it to `store`, which returns why it couldn't be saved.
    mutating func save(for provider: CloudProvider, _ store: (String) -> String?) {
        error = provider.keyProblem(key) ?? store(key)
        if error == nil { text = "" }
    }
}

/// The field and its Save button.
struct APIKeyField: View {
    let provider: CloudProvider
    @Binding var draft: APIKeyDraft
    let width: CGFloat
    let save: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            SecureField(provider.keyPlaceholder, text: $draft.text)
                .textFieldStyle(.plain)
                .font(DS.Font.body)
                .foregroundStyle(DS.text)
                .padding(.horizontal, 8)
                .frame(width: width, height: 26)
                .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                .onSubmit(save)
                .accessibilityLabel("\(provider.name) API key")
            Button("Save", action: save)
                .buttonStyle(.ds(.primary, small: true))
                .disabled(draft.isBlank)
        }
    }
}

/// The line with it: what was wrong with the key, or where to get one.
struct APIKeyNote: View {
    let provider: CloudProvider
    let error: String?

    var body: some View {
        if let error {
            Text(error).font(DS.Font.caption).foregroundStyle(DS.catSpelling)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Link("Get a key at \(provider.keysPage.host() ?? provider.name)", destination: provider.keysPage)
                .font(DS.Font.caption)
                .foregroundStyle(DS.brand)
        }
    }
}
