import Foundation

/// The identity of one source frame (ARCHITECTURE.md section 3.1).
struct FrameIdentity: Equatable, Sendable {
    let sessionID: UUID
    let epoch: UInt64
    let frameID: UInt64
}

struct ScheduledFrame<Payload> {
    let identity: FrameIdentity
    let payload: Payload
}

/// Holds one active frame and one pending frame (ARCHITECTURE.md section 3.2).
/// It does no work on a frame: the owner starts each frame that a call returns, and reports its completion.
final class FrameScheduler<Payload>: @unchecked Sendable {
    let sessionID = UUID()
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    private var nextFrameID: UInt64 = 0
    private var active: FrameIdentity?
    private var pending: ScheduledFrame<Payload>?

    /// Gives the new frame its identity. Returns the frame when the owner must start it now.
    /// When a frame is active, the new frame becomes the pending frame, and `replaced` tells that it took the place of an older pending frame.
    func submit(_ payload: Payload) -> (start: ScheduledFrame<Payload>?, replaced: Bool) {
        lock.withLock {
            let frame = ScheduledFrame(
                identity: FrameIdentity(sessionID: sessionID, epoch: epoch, frameID: nextFrameID), payload: payload)
            nextFrameID += 1
            guard active != nil else {
                active = frame.identity
                return (frame, false)
            }
            let replaced = pending != nil
            pending = frame
            return (nil, replaced)
        }
    }

    /// Ends the work on the active frame. `publish` runs only when the frame is from the current epoch.
    /// It runs before a change of epoch can start, so no result of an old epoch is published after `advanceEpoch` returns.
    /// Returns the pending frame when the owner must start it now.
    func complete(
        _ identity: FrameIdentity, ifCurrent publish: () -> Void = {}
    ) -> (current: Bool, next: ScheduledFrame<Payload>?) {
        lock.withLock {
            guard active == identity else {
                assertionFailure("Completion of a frame that is not active")
                return (false, nil)
            }
            let current = identity.epoch == epoch
            if current { publish() }
            let next = pending
            pending = nil
            active = next?.identity
            return (current, next)
        }
    }

    /// A change of camera, format, model, or profile. The pending frame is dropped, and `true` tells that there was one.
    /// The active frame stays active until its completion: the limit of one active frame includes work of an old epoch.
    func advanceEpoch() -> Bool {
        lock.withLock {
            epoch += 1
            defer { pending = nil }
            return pending != nil
        }
    }
}
