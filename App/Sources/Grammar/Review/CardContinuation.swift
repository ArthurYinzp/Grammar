import Foundation

/// What becomes of the card after an Apply. In most apps it glides on to the next fix; in some it hides for the write and
/// comes back once the next fix is underlined. Either can fail when the field moves meanwhile, which the log then says.
@MainActor
final class CardContinuation {
    private var movingOn: (since: Date, app: String)?
    private var returning: (id: Int, since: Date, app: String)?
    private var deadline: DispatchWorkItem?
    private var lastID = 0

    /// The card stays up and moves to the next fix.
    var isMovingOn: Bool { movingOn != nil }

    func moveOn(in app: String) { movingOn = (Date(), app) }
    func stopMovingOn() { movingOn = nil }

    /// The card went away though it was to stay on the next fix: logged when that is recent.
    func cardGone(_ why: String) {
        guard let m = movingOn else { return }
        movingOn = nil
        guard Date().timeIntervalSince(m.since) < 3 else { return }
        Log.write("apply: the card didn't stay on the next fix in \(m.app): \(why)")
    }

    /// The card is hidden and comes back on the next fix (`takeReturn`), within 3 s. `reviewIsOpen` is asked then.
    func waitToReturn(in app: String, reviewIsOpen: @escaping () -> Bool) {
        deadline?.cancel()
        lastID += 1
        let id = lastID
        returning = (id, Date(), app)
        let work = DispatchWorkItem { [weak self] in
            guard let self, let r = self.returning, r.id == id else { return }
            self.returning = nil
            self.deadline = nil
            if reviewIsOpen() {
                Log.write("apply: the card didn't come back in \(r.app): the next fix wasn't underlined within 3 s")
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    var isWaitingToReturn: Bool { returning != nil }
    func stopWaiting() { returning = nil }

    /// The next fix is underlined: true when the card may still come back on it.
    func takeReturn() -> Bool {
        guard let r = returning else { return false }
        returning = nil
        return Date().timeIntervalSince(r.since) < 3
    }

    /// The review ended.
    func reset() {
        deadline?.cancel()
        deadline = nil
        returning = nil
        movingOn = nil
    }
}
