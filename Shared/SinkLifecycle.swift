import Foundation

/// The device queue owns this state. A start callback can precede the streaming client list.
struct SinkLifecycle {
    private var owner: UUID?
    private var active = false
    private(set) var generation = 0

    mutating func authorize(_ id: UUID) -> Bool {
        guard owner == nil || owner == id else { return false }
        owner = id
        return true
    }

    /// Return an ID only when a new read loop must start.
    mutating func reconcile(streaming: [UUID], stopped: Bool = false) -> UUID? {
        guard let owner else { return nil }
        guard streaming.contains(owner) else {
            if active || stopped { disconnect(owner) }
            return nil
        }
        guard !active else { return nil }
        active = true
        generation += 1
        return owner
    }

    mutating func disconnect(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        active = false
        generation += 1
    }
}
