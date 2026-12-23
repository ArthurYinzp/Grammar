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
        let gate = FieldGate(settings: settings, messages: messages)
        guard let front = gate.frontApp(whenOff: .short) else { return }
        let snippets = Snippets.parse(settings.snippetsText)
        guard !snippets.items.isEmpty else {
            messages.toast(.info, String(localized: "No snippets yet"), opens: .writing)
            return
        }
        task?.cancel()
        task = Task {
            guard let snap = await gate.read(front), !Task.isCancelled else { return }
            expand(snippets, in: snap)
        }
    }

    func expand(_ snippets: Snippets, in snap: FieldSnapshot) {
        guard let sel = snap.selection, sel.length == 0,
              let edit = snippets.expansion(in: snap.text, caret: sel.location) else {
            messages.toast(.info, String(localized: "No snippet before the caret"), near: snap.frame)
            return
        }
        let outcome = SurfaceWriteCoordinator.replace(
            in: snap.surface, pid: snap.pid, range: edit.range,
            original: edit.original, replacement: edit.replacement, expected: snap.text
        )
        Log.write("snippet: \(outcome.isWritten ? "expanded" : "not written (\(outcome))")")
        if !outcome.isWritten { messages.toast(.error, String(localized: "This app didn't accept the change"), near: snap.frame) }
    }
}
