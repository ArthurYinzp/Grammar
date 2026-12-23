import AppKit
import ApplicationServices
import GrammarCore

/// How `AX.replace` reads and selects a field whose text isn't the element's own value (a surface that reads
/// through text markers, `MarkerEditorSurface`). Without one, `AX.replace` uses `AX.text` / `AX.select` on the element.
struct FieldAccess {
    let read: () -> String?
    /// Selects the range of the text as just read and proves it, like `AX.select`.
    let select: (NSRange, String) -> Bool
}

/// What a write asks of the system around the field: which app has the keyboard, and sending it a key. The tests put
/// their own window in its place.
struct KeyTarget {
    var frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var focused: (pid_t) -> AXUIElement? = { AX.focusedElement(pid: $0) }
    var post: (CGKeyCode, CGEventFlags) -> Void = { AX.postKey($0, flags: $1) }
}

/// The one verified replacement of a range in a field: by the Accessibility API, else by select + paste.
extension AX {
    nonisolated(unsafe) static var keys = KeyTarget()

    /// Gecko's `AXSelectedText` setter ignores the selection it reports: in a `contenteditable` it replaced the
    /// whole field with the replacement, in a `<textarea>` it wrote at another offset (Firefox, 2026-11-20), while
    /// `AXSelectedTextRange` and `AXSelectedText` read back the range asked for, so `select`'s proof can't catch
    /// it. These apps are written by select + paste only.
    static func neverWritesByAccessibility(pid: pid_t) -> Bool { AppQuirks.isGecko(pid: pid) }

    /// Polls the element's text (`text(el)`) until `done` accepts it or `timeout` passes.
    /// Chromium and Electron update AXValue asynchronously after a write.
    static func waitForValue(_ el: AXUIElement, timeout: TimeInterval, read: (() -> String?)? = nil,
                             until done: (String?) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if done(read.map { $0() } ?? text(el)) { return true }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    /// Polls `isFocused` until it holds or `timeout` passes. After our key panel hides, focus goes back to the
    /// target app's window a moment later (Electron reports no focused field while its window isn't key).
    /// A focused element that shows the very same text as `el` (`isTextTwin`) counts as `el`.
    static func waitForFocus(_ el: AXUIElement, pid: pid_t, timeout: TimeInterval, orHolders holders: [AXUIElement] = []) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let f = keys.focused(pid) {
                if CFEqual(f, el) || holders.contains(where: { CFEqual($0, f) }) { return true }
                if isTextTwin(f, of: el) {
                    Log.write("focus: on another field that shows the same text (a page of the same document); counts as the field")
                    return true
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    /// True when `other` is one of the fields `el` says it shares its text with (`AXSharedTextUIElements`) and holds
    /// exactly `el`'s value. Pages (probed 2026-11-30) gives every page of a document its own `Body` text area, each
    /// with the whole text and counting in it; selecting a fix on another page moves the focus to that page's area,
    /// and a paste there lands in the same text at the same selection. Word's pages hold only their own text, so
    /// they never pass.
    static func isTextTwin(_ other: AXUIElement, of el: AXUIElement) -> Bool {
        guard let list = copy(el, "AXSharedTextUIElements") as? [AXUIElement],
              list.contains(where: { CFEqual($0, other) }),
              let mine = string(el, kAXValueAttribute), !mine.isEmpty,
              let theirs = string(other, kAXValueAttribute) else { return false }
        return mine == theirs
    }

    /// Replaces `range` (which must still contain `original`) with `replacement` in `el`.
    ///
    /// Success means: the field changed, and everything up to the end of the replacement is what we expect.
    /// Text after the range isn't compared: some apps report it slightly differently after an edit, and
    /// edits are applied from the end, so that text was already handled.
    /// Tries the Accessibility API first. Falls back to select + paste only if the field is still untouched,
    /// the range could be selected, and `el` is still focused, so a keystroke never lands in another field.
    /// Paste uses the clipboard; the caller holds `Clipboard` around the whole apply, which restores it once after.
    /// `beforeKeystroke` runs before the fallback's focus check and keys (e.g. to hide our panel so the keys reach
    /// the field); it runs only when the field is provably untouched.
    /// `pasteOnly` skips the Accessibility write (and its 1 s wait) when an earlier fix in this session already
    /// needed the paste fallback; so does a field of a kind that ignored it before (`PasteOnly`, learned while
    /// Grammar runs). The paste path keeps all of its checks. An editable web area (Mail compose)
    /// always pastes: it has no `AXSelectedText` to set, and its range is selected through text markers.
    /// `focusHolders`: elements whose focus also counts as the field's (a block editor's page-wide root, which the
    /// app reports as focused while its window isn't key, wherever the selection is); the range is selected again
    /// and proven before any key goes out, so the paste can only land where the proven selection is.
    static func replace(in el: AXUIElement, pid: pid_t, range: NSRange, original: String, replacement: String,
                        pasteOnly: Bool = false, beforeKeystroke: () -> Void = {},
                        normalize: @escaping (String) -> String = { $0 },
                        focusHolders: [AXUIElement] = [], access: FieldAccess? = nil,
                        heartbeat: () -> Void = {}) -> WriteOutcome {
        // How the field is read and selected: `AX.text` / `AX.select` on `el`, or the surface's own (`access`).
        let readRaw: () -> String? = access?.read ?? { text(el) }
        let selectRange: (NSRange, String) -> Bool = access?.select ?? { select(el, $0, in: $1) }
        let waitForField = { (timeout: TimeInterval, done: (String?) -> Bool) -> Bool in
            waitForValue(el, timeout: timeout, read: readRaw, until: done)
        }
        // What the field holds, as the caller compares it (`normalize`: a surface whose app swaps equivalent
        // characters by itself; the identity for every other field).
        let read = { readRaw().map(normalize) }
        let tag = "edit @\(range.location)+\(range.length) \(Log.pair(original, replacement))"
        guard let raw = readRaw() else {
            Log.write("\(tag): can't read value")
            return .failed
        }
        let before = normalize(raw)
        let bns = before as NSString
        guard NSMaxRange(range) <= bns.length, bns.substring(with: range) == original else {
            Log.write("\(tag): field no longer has the original text there: \(Log.snippet(before, around: range))")
            return .textChanged
        }
        // Quotes and NBSP compared folded (`QuoteFolding`): apps that curl a pasted quote (Slack: "doesn't" →
        // "doesn’t") wrote the fix all the same. Also verify the immediate boundary right after `range` so a Smart
        // Paste space injected into a word or doubling a space isn't silently accepted as a clean write.
        let applied: (String?) -> Bool = { v in
            guard let v else { return false }
            return Edit.matchesAppliedWrite(before: before, after: v, range: range, replacement: replacement)
        }

        var written = false
        var triedAccessibility = false
        // A field of a kind that already ignored the Accessibility write and took the paste (Slack) pastes at once.
        let kind = PasteOnly.kind(of: el, pid: pid)
        let learnedPasteOnly = PasteOnly.contains(kind)
        if !pasteOnly, access == nil, !learnedPasteOnly, !isEditableWebArea(el), !neverWritesByAccessibility(pid: pid) {
            // The selection is proven (its text is `original`) before anything is written: Chrome's offsets can
            // land elsewhere while reading back as the range asked for.
            triedAccessibility = selectRange(range, raw)
            written = triedAccessibility && setSelectedText(el, replacement)
            // A busy web editor shows the write late: pasting before that would put the fix in on top of itself. A
            // field that ignores the write costs the whole second once, then it's known (`PasteOnly`).
            if waitForField(written ? 1 : 0.08, { applied($0.map(normalize)) }) {
                Log.write("\(tag): ok (accessibility" + (written ? ")" : ", though the app reported an error)"))
                return .written
            }
        }

        // Only fall back if the field is provably untouched; otherwise we'd risk a double insert.
        let now = read()
        guard now == before else {
            Log.write("\(tag): write=\(written), value changed unexpectedly: \(Log.snippet(now ?? "<nil>", around: range))")
            return .failed
        }
        // Our panels go first: while one of them is key, the target app may report no focused field (Electron,
        // e.g. Obsidian), and the keystrokes must reach the field anyway. The focus check itself stays strict.
        beforeKeystroke()
        // Keystrokes go to the frontmost app: it must be the field's (our panels never activate).
        guard keys.frontmost() == pid else {
            Log.write("\(tag): write=\(written), field unchanged but its app isn't in front; no paste fallback")
            return .untouchedFocusLost
        }
        guard waitForFocus(el, pid: pid, timeout: 0.5, orHolders: focusHolders) else {
            Log.write("\(tag): write=\(written), field unchanged and no longer focused (\(focusDescription(pid: pid))); no paste fallback")
            return .untouchedFocusLost
        }
        guard selectRange(range, raw) else {
            Log.write("\(tag): write=\(written), field unchanged, and can't select the range for the paste fallback")
            return .untouchedSelectionFailed
        }
        let outcome: WriteOutcome
        if replacement.isEmpty {
            guard range.length > 0 else { return .written }
            keys.post(51, [])  // Delete removes the selected range
            outcome = waitForField(1.5, { applied($0.map(normalize)) }) ? .written : .failed
        } else {
            // A second paste route runs only after a grace period with the field exactly as before (a slow app may
            // still take the first paste), then with the field focused, in front, and the range selected and proven
            // again. One paste changes the length by exactly this much; a second route must match it.
            let expectedLength = bns.length - range.length + (replacement as NSString).length
            let settle: () -> PasteSettle = {
                guard waitForField(1.0, { $0.map(normalize) != before }) else { return .quiet }
                return applied(read()) ? .landedLate : .changed
            }
            let readyForSecondTry: () -> Bool = {
                guard read() == before else {
                    Log.write("\(tag): the field changed after the first paste; no second try")
                    return false
                }
                guard keys.frontmost() == pid else {
                    Log.write("\(tag): another app came to the front after the paste (\(frontmostName())); no second try")
                    return false
                }
                guard waitForFocus(el, pid: pid, timeout: 0.3, orHolders: focusHolders), selectRange(range, raw) else {
                    Log.write("\(tag): the field lost its focus or selection after the paste; no second try")
                    return false
                }
                return true
            }
            outcome = paste(replacement, pid: pid, tag: tag, heartbeat: heartbeat,
                            landed: { waitForField(1.5, { applied($0.map(normalize)) }) },
                            settle: settle, readyForSecondTry: readyForSecondTry,
                            onePaste: { read().map { ($0 as NSString).length == expectedLength } ?? false })
        }
        let ok = outcome.isWritten
        if !replacement.isEmpty { Clipboard.shared.pasteSettled(ok) }
        let after = Log.snippet(read() ?? "<nil>", around: range)
        Log.write("\(tag): " + (ok ? "ok (paste fallback)" : "paste fallback failed: \(after)"))
        if PasteOnly.record(kind, triedAccessibility: triedAccessibility, pasted: ok) {
            Log.write("write: \(kind.role)\(kind.classes.isEmpty ? "" : " .\(kind.classes)") in pid \(pid) ignores "
                + "the Accessibility write; later writes there paste at once")
        } else if learnedPasteOnly, !ok {
            PasteOnly.forget(kind)
            Log.write("write: the paste didn't show up either; the next write tries Accessibility again")
        }
        return outcome
    }

    static func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Puts `text` on the clipboard and sends ⌘V. The clipboard the user had is saved first and goes back when the
    /// apply ends (`Clipboard`).
    static func pasteNow(_ text: String) {
        Clipboard.shared.paste(text)
        keys.post(9, .maskCommand)  // 9 = V
    }

    /// Pastes `text` over the proven selection and reports a typed `WriteOutcome` (`.written`, `.pasteBlocked`, or `.failed`).
    private static func paste(_ text: String, pid: pid_t, tag: String, heartbeat: () -> Void,
                              landed: () -> Bool, settle: () -> PasteSettle,
                              readyForSecondTry: () -> Bool, onePaste: () -> Bool) -> WriteOutcome {
        func viaKeys() -> Bool {
            heartbeat()
            pasteNow(text)
            return landed()
        }
        func viaMenu() -> MenuPasteResult {
            heartbeat()
            guard let item = MenuPaste.item(pid: pid, heartbeat: heartbeat) else {
                Log.write("\(tag): no Paste menu item found in pid \(pid)")
                return .noItem
            }
            heartbeat()
            Clipboard.shared.ensure(text)
            AXUIElementSetMessagingTimeout(item, 1.0)
            let start = Date()
            let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            Log.write("\(tag): pressed the app's Paste menu item (\(ms) ms\(result == .success ? "" : ", AX error \(result.rawValue)"))")
            heartbeat()
            if landed() { return .landed }
            return result == .cannotComplete ? .mayLandLate : .failed
        }
        /// After a route that didn't show up in time. `late`: it showed up during the grace period after all.
        func mayTrySecond(late: inout Bool) -> Bool {
            heartbeat()
            switch settle() {
            case .landedLate:
                Log.write("\(tag): the paste showed up late; no second try")
                late = true
                return false
            case .changed:
                Log.write("\(tag): the field changed after the paste; no second try")
                return false
            case .quiet:
                heartbeat()
                return readyForSecondTry()
            }
        }
        func secondCounts(_ route: String) -> WriteOutcome {
            guard onePaste() else {
                Log.write("\(tag): the \(route) paste showed up, but the text changed by more than one paste; reported as failed")
                return .failed
            }
            return .written
        }

        var late = false
        if MenuPaste.prefersMenu(pid: pid) {
            switch viaMenu() {
            case .landed:
                return .written
            case .mayLandLate:
                Log.write("\(tag): the menu press timed out and may still run; no ⌘V after it")
                return .failed
            case .failed, .noItem:
                break
            }
            guard mayTrySecond(late: &late) else { return late ? .written : .failed }
            guard viaKeys() else { return .pasteBlocked }
            guard secondCounts("⌘V") == .written else { return .failed }
            MenuPaste.forget(pid: pid)
            Log.write("\(tag): ⌘V worked again in pid \(pid); later pastes there send ⌘V first")
            return .written
        }

        if viaKeys() { return .written }
        Log.write("\(tag): ⌘V didn't show up in the field; trying the app's Paste menu item after a grace period")
        guard mayTrySecond(late: &late) else { return late ? .written : .failed }
        guard viaMenu() == .landed else { return .pasteBlocked }
        guard secondCounts("menu") == .written else { return .failed }
        MenuPaste.learn(pid: pid)
        Log.write("\(tag): ok through the Paste menu item; another app may hold ⌘V. Later pastes in pid \(pid) use the menu first")
        return .written
    }

    enum PasteSettle { case quiet, landedLate, changed }
    private enum MenuPasteResult { case landed, failed, mayLandLate, noItem }

    private static func frontmostName() -> String {
        NSWorkspace.shared.frontmostApplication.map { $0.bundleIdentifier ?? $0.localizedName ?? "pid \($0.processIdentifier)" } ?? "none"
    }
}
