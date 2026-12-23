import AppKit
import GrammarCore

/// The AI-risk sentences of the document panel over the field they are in. They follow the text on scrolls, window moves
/// and resizes, and are off the screen while the field holds another text, another app is in front or the field is gone.
@MainActor
final class OriginalityHighlights {
    struct Content {
        let snapshot: FieldSnapshot
        /// Where the panel's text starts in the field.
        let offset: Int
        let entries: [AIHighlightLayout.Entry]
    }

    /// The field's app is in front, or Grammar is (a click in the panel). Tests answer for themselves.
    var isInFront: (pid_t) -> Bool = { pid in
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return front == pid || front == getpid()
    }

    private let overlay = AIRiskOverlay()
    private var content: Content?
    private var watcher: FieldWatcher?
    private var redraw: DispatchWorkItem?
    /// What is on screen; nil: nothing.
    private(set) var shown: [AIRiskMark]?

    func show(_ c: Content) {
        let sameField = content.map { $0.snapshot.surface === c.snapshot.surface } ?? false
        content = c
        if !sameField || watcher == nil { watch(c.snapshot) }
        draw()
    }

    func hide() {
        content = nil
        watcher?.stop()
        watcher = nil
        takeDown()
    }

    /// Another app came forward, or the field's app came back.
    func appActivated() { draw() }

    /// Another Space came forward: the field may not be on it.
    func spaceChanged() {
        takeDown()
        drawSoon(after: 0.3)
    }

    private func takeDown() {
        redraw?.cancel()
        redraw = nil
        shown = nil
        overlay.hide()
    }

    private func watch(_ snap: FieldSnapshot) {
        watcher?.stop()
        let w = FieldWatcher(pid: snap.pid, surface: snap.surface, observeField: true)
        w.onValueChanged = { [weak self] in self?.draw() }
        w.onFieldGone = { [weak self] in self?.hide() }
        w.onLayoutChanged = { [weak self] in
            // They'd sit on the wrong lines while the text moves.
            self?.overlay.suspend()
            self?.drawSoon(after: 0.15)
        }
        // Moves and edits the app doesn't announce, and positions that settle late.
        w.onTick = { [weak self] in
            guard let self, self.redraw == nil else { return }
            self.draw()
        }
        watcher = w
    }

    private func drawSoon(after delay: TimeInterval) {
        redraw?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.redraw = nil
            self?.draw()
        }
        redraw = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func draw() {
        guard let c = content else { return }
        let snap = c.snapshot
        guard !c.entries.isEmpty, isInFront(snap.pid), snap.surface.text() == snap.text,
              let result = AIHighlightLayout.marks(entries: c.entries, in: snap.text, offset: c.offset, surface: snap.surface,
                                                   clip: snap.surface.visibleFrame() ?? snap.surface.frame()) else {
            takeDown()
            return
        }
        redraw?.cancel()
        redraw = nil
        shown = result.marks
        overlay.show(result.marks, clip: result.clip)
    }
}
