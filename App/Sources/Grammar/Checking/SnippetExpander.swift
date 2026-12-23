import AppKit
import GrammarChecks

/// ⌃⌥E: expands the snippet trigger before the caret in the focused field. The write is the review's verified one:
/// the trigger must still be at the range.
@MainActor
final class SnippetExpander {
    private let settings: AppSettings
    private let messages: MessagePresenter
    private var task: Task<Void, Never>?

    init(settings: AppSettings, messages: MessagePresenter) {
        self.settings = settings
        self.messages = messages
    }

    func expand() {
        let snippets = Snippets.parse(settings.snippetsText)
        guard !snippets.items.isEmpty,
              let front = FieldGate(settings: settings, messages: messages).frontApp(whenOff: .none) else { return }
        task?.cancel()
        task = Task {
            guard let snap = try? await FieldReader.snapshot(pid: front.processIdentifier), !Task.isCancelled else { return }
            expand(snippets, in: snap)
        }
    }

    private func expand(_ snippets: Snippets, in snap: FieldSnapshot) {
        guard let sel = snap.selection, sel.length == 0,
              let edit = snippets.expansion(in: snap.text, caret: sel.location) else { return }
        let outcome = SurfaceWriteCoordinator.replace(
            in: snap.surface, pid: snap.pid, range: edit.range,
            original: edit.original, replacement: edit.replacement, expected: snap.text
        )
        Log.write("snippet: \(outcome.isWritten ? "expanded" : "not written (\(outcome))")")
        if !outcome.isWritten { messages.toast(.error, String(localized: "The snippet couldn't be written into this field."), near: snap.frame) }
    }
}
