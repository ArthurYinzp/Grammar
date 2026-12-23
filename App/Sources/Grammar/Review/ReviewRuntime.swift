import AppKit
import GrammarCore

/// The field watcher, the scroll detector and the pending redraws and looks of one review, so that `endSession` clears
/// them in one call.
@MainActor
struct ReviewSessionRuntime {
    var watcher: FieldWatcher?
    var relayout: DispatchWorkItem?
    var focusGraceWork: FocusGraceToken?
    var settling: (marks: [UnderlineMark], tries: Int)?
    var scrollChanges = ScrollChangeDetector()
    var lastTextMove: Date?
    var lastSyncCarried = false
    var restCheckDue = false
    var valueCheck: DispatchWorkItem?
    var scrollCheck: DispatchWorkItem?

    mutating func reset() {
        focusGraceWork?.cancel()
        focusGraceWork = nil
        settling = nil
        scrollChanges = ScrollChangeDetector()
        lastTextMove = nil
        lastSyncCarried = false
        restCheckDue = false
        watcher?.stop()
        watcher = nil
        relayout?.cancel()
        relayout = nil
        valueCheck?.cancel()
        valueCheck = nil
        scrollCheck?.cancel()
        scrollCheck = nil
    }
}
