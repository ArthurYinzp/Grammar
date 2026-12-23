import AppKit
import GrammarCore

/// Suppression actions on the current fix (ignore instance, mute rule, mute category in app, add word to
/// personal dictionary). Separated from `ReviewController` to keep session lifecycle concise.
extension ReviewController {
    /// ⇥ / Ignore: keep the text as it is. With underlines the card closes and the fix's underline goes; in
    /// the fallback the card moves on to the next fix.
    func ignoreCurrent() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current else { return }
        checks.ignore(s.list.fixes[i].edit, in: s.list.text)
        s.list.skip(at: i)
        session = s
        finishAfterSuppress(s)
    }

    func muteCurrentRule() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current, let ruleID = s.list.fixes[i].ruleID, !ruleID.isEmpty else { return }
        checks.muteRule(ruleID)
        // Skip every pending fix from the same rule in this open session immediately.
        for j in s.list.fixes.indices where s.list.fixes[j].status == .pending && s.list.fixes[j].ruleID == ruleID {
            s.list.skip(at: j)
        }
        session = s
        messages.toast(.info, String(localized: "Turned off this rule."),
                       detail: String(localized: "Restore it anytime in Settings › Writing"), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    func muteCurrentCategoryInApp() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current,
              let app = NSRunningApplication(processIdentifier: s.snapshot.pid),
              let bundleID = app.bundleIdentifier else { return }
        let category = s.list.fixes[i].category
        checks.muteCategory(category, in: bundleID)
        // Skip every pending fix of the same category in this open session immediately.
        for j in s.list.fixes.indices where s.list.fixes[j].status == .pending && s.list.fixes[j].category == category {
            s.list.skip(at: j)
        }
        session = s
        messages.toast(.info, String(localized: "Muted \(category.title) in \(app.localizedName ?? bundleID)."),
                       detail: String(localized: "Restore it anytime in Settings › Writing"), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    func addCurrentWordToDictionary() {
        if syncLive() { return }
        guard var s = session, let i = s.list.current else { return }
        let word = s.list.fixes[i].edit.original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !word.contains(where: \.isWhitespace) else { return }
        var lines = settings.dictionaryText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !lines.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            lines.append(word)
            settings.dictionaryText = lines.joined(separator: "\n")
        }
        // Skip every pending fix targeting the newly added dictionary word in this open session immediately.
        for j in s.list.fixes.indices where s.list.fixes[j].status == .pending {
            let candidate = s.list.fixes[j].edit.original.trimmingCharacters(in: .whitespacesAndNewlines)
            if j == i || candidate.caseInsensitiveCompare(word) == .orderedSame {
                s.list.skip(at: j)
            }
        }
        session = s
        messages.toast(.success, String(localized: "Added “\(word)” to dictionary."), near: s.snapshot.frame)
        finishAfterSuppress(s)
    }

    private func finishAfterSuppress(_ s: ReviewSession) {
        guard s.mode == .underlines else {
            showCard()
            return
        }
        if s.island {
            if s.list.isDone { reviewDone() } else { refreshUnderlines(); showIsland() }
            return
        }
        popup.hide()
        overlay.current = nil
        if s.list.isDone { reviewDone() } else { refreshUnderlines() }
    }
}
