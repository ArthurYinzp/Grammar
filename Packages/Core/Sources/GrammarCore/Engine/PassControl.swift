import Foundation

/// Shared between a `CheckScheduler` and the pass it started: the scheduler stops the pass when the text
/// changes, and reads which text the pass is waiting on, to cancel that request when the text is gone.
public final class PassControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var inFlight: String?

    public init() {}

    public var isStopped: Bool { lock.withLock { stopped } }
    public func stop() { lock.withLock { stopped = true } }

    /// The text of the request the pass is waiting on, if any.
    public var inFlightText: String? { lock.withLock { inFlight } }
    func setInFlight(_ text: String?) { lock.withLock { inFlight = text } }
}
