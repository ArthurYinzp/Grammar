import AppKit
import GrammarChecks

/// ⌃⌥E: expands the snippet trigger before the caret in the focused field. The write is the review's verified one:
/// the trigger must still be at the range.
@MainActor
final class SnippetExpander {
    private let settings: AppSettings
    private let messages: MessagePresenter

    init(settings: AppSettings, messages: MessagePresenter) {
        self.settings = settings
        self.messages = messages
    }

    func expand() {
        let snippets = Snippets.parse(settings.snippetsText)
        guard !snippets.items.isEmpty else { return }
        guard AX.isTrusted(prompt: false) else {
            messages.showAccessibilityMissing()
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid(),
              settings.effectiveAppMode(front.bundleIdentifier) != .off,
              let snap = try? AX.snapshot(pid: front.processIdentifier),
              let sel = snap.selection, sel.length == 0,
              let edit = snippets.expansion(in: snap.text, caret: sel.location) else { return }
        // Hold review keys and restore the clipboard if a paste fallback is used.
        let ok = KeyGuard.shared.holding {
            Clipboard.shared.holding {
                snap.surface.replace(pid: snap.pid, range: edit.range, original: edit.original, replacement: edit.replacement,
                                     expected: snap.text, pasteOnly: false, beforeKeystroke: {})
            }
        }
        Log.write("snippet: \(ok ? "expanded" : "not written")")
        if !ok { messages.toast(.error, String(localized: "The snippet couldn't be written into this field."), near: snap.frame) }
    }
}
