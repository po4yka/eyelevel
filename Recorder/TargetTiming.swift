import Foundation

/// These times use the host clock. Only the Metal drawable supplies the middle value.
struct TargetTiming: Codable, Equatable {
    static let source = "metal-presented-time-v1"
    static let limit = 2.0

    let requestedSeconds: Double
    let presentedSeconds: Double
    let confirmedSeconds: Double

    /// Measure the clock offset in a short interval. A delayed handler still uses the original key time.
    static func keyTime(
        _ stamp: Double, host: () -> Double = hostSeconds,
        uptime: () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) -> Double? {
        guard stamp.isFinite, stamp >= 0 else { return nil }
        let tolerance = 0.001
        for _ in 0..<3 {
            let before = host()
            let now = uptime()
            let after = host()
            guard (0...tolerance).contains(after - before) else { continue }
            let age = now - stamp
            guard age.isFinite, age >= -tolerance else { return nil }
            let time = before + (after - before) / 2 - max(age, 0)
            return time >= 0 ? time : nil
        }
        return nil
    }

    func valid(after trigger: Double) -> Bool {
        trigger.isFinite && trigger >= 0 && trigger <= requestedSeconds && presentedSeconds > 0
            && requestedSeconds <= presentedSeconds && presentedSeconds <= confirmedSeconds
            && confirmedSeconds - requestedSeconds <= Self.limit
    }
}

struct TargetSubmission: Equatable {
    let event: TargetEvent
    let requested: Double

    func confirmed(at time: Double, received: Double) throws -> TargetEvent {
        let timing = TargetTiming(requestedSeconds: requested, presentedSeconds: time, confirmedSeconds: received)
        guard timing.valid(after: event.hostSeconds) else {
            throw RecorderError.file("missing or invalid display presentation")
        }
        var result = event
        result.timing = timing
        return result
    }
}

/// Keep one drawable in flight. A late callback must never acknowledge a different symbol.
struct PresentationGate {
    private(set) var pending: TargetSubmission?
    private(set) var queuedKey: (Orientation, Double)?
    private(set) var lostFocus = false

    mutating func submit(_ event: TargetEvent, at time: Double) throws -> TargetSubmission {
        guard pending == nil, time >= event.hostSeconds else { throw RecorderError.file("invalid display request") }
        let submission = TargetSubmission(event: event, requested: time)
        pending = submission
        return submission
    }

    mutating func key(_ orientation: Orientation, at time: Double) {
        guard let pending, pending.event.kind == .shown, time >= pending.requested, queuedKey == nil else { return }
        queuedKey = (orientation, time)
    }

    mutating func interrupt() {
        if pending?.event.kind == .shown { lostFocus = true }
    }

    mutating func confirm(_ submission: TargetSubmission, at time: Double, received: Double) throws -> TargetEvent {
        guard pending == submission else { throw RecorderError.file("unexpected presentation callback") }
        let result = try submission.confirmed(at: time, received: received)
        pending = nil
        queuedKey = nil
        lostFocus = false
        return result
    }
}
