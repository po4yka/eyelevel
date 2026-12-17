import Foundation

/// The direction of the gap of the symbol. The user reads it and answers with an arrow key.
enum Orientation: String, Codable, CaseIterable {
    case up, down, left, right
}

struct FixationTarget: Codable, Equatable {
    let index: Int
    /// The center of the symbol as a fraction of the screen width and height, from the top left corner.
    let x: Double
    let y: Double
    let orientation: Orientation
}

/// A change of what the screen shows, or an answer of the user. `answered`, `timeout`, `interrupted`, and `ended` remove the symbol.
struct TargetEvent: Codable, Equatable {
    enum Kind: String, Codable {
        /// `interrupted`: the window lost the keyboard with the symbol on the screen. `ended`: the recording ended with the symbol on the screen.
        case shown, answered, timeout, interrupted, ended
    }

    let kind: Kind
    /// The time of the control decision or key press. The drawable confirms the transition separately.
    let hostSeconds: Double
    let target: FixationTarget
    var answer: Orientation?
    var timing: TargetTiming?

    /// The answer is the orientation of the target. A wrong answer rejects the fixation.
    var isCorrect: Bool { answer == target.orientation }
}

enum FixationPlan {
    /// Design values: the time for an answer, and the time without a symbol between two targets.
    static let timeout = 5.0
    static let pause = 0.7

    /// Five positions on each axis, with more of them near the center (DATA_AND_TRAINING.md section 3.3).
    static let positions: [Double] = [-1, -0.5, 0, 0.5, 1].map { 0.5 + 0.45 * ($0 < 0 ? -1 : 1) * pow(abs($0), 1.5) }

    /// Each pass shows each position of the grid one time, in a random order, with a random orientation.
    static func targets<Generator: RandomNumberGenerator>(count: Int, using generator: inout Generator)
        -> [FixationTarget]
    {
        var grid: [(Double, Double)] = []
        while grid.count < count {
            grid += positions.flatMap { y in positions.map { ($0, y) } }.shuffled(using: &generator)
        }
        return grid.prefix(count).enumerated().map { index, position in
            FixationTarget(
                index: index, x: position.0, y: position.1,
                orientation: Orientation.allCases.randomElement(using: &generator) ?? .up)
        }
    }
}

/// Decides what the screen shows. It has no clock: the caller gives the host time.
struct FixationSession {
    private(set) var visible: FixationTarget?
    private var remaining: ArraySlice<FixationTarget>
    /// With a symbol: the time of the timeout. Without a symbol: the time to show the next one.
    private var changeAt: Double
    private var shownAt = 0.0

    var isFinished: Bool { visible == nil && remaining.isEmpty }

    init(targets: [FixationTarget], start: Double) {
        remaining = targets[...]
        changeAt = start + FixationPlan.pause
    }

    mutating func startPause(at time: Double) { changeAt = time + FixationPlan.pause }

    /// Rebase the next deadline only after the display reports the change.
    mutating func presented(_ event: TargetEvent, at time: Double) {
        if event.kind == .shown {
            shownAt = time
            changeAt = time + FixationPlan.timeout
        } else {
            changeAt = time + FixationPlan.pause
        }
    }

    mutating func tick(at now: Double) -> TargetEvent? {
        guard now >= changeAt else { return nil }
        if let target = visible {
            visible = nil
            changeAt = now + FixationPlan.pause
            return TargetEvent(kind: .timeout, hostSeconds: now, target: target)
        }
        guard let next = remaining.popFirst() else { return nil }
        visible = next
        shownAt = now
        changeAt = now + FixationPlan.timeout
        return TargetEvent(kind: .shown, hostSeconds: now, target: next)
    }

    /// An answer without a symbol on the screen has no event.
    mutating func answer(_ orientation: Orientation, at now: Double) -> TargetEvent? {
        guard let target = visible, now >= shownAt else { return nil }
        // An answer after the time for an answer is a timeout.
        if now >= changeAt { return tick(at: now) }
        visible = nil
        changeAt = now + FixationPlan.pause
        return TargetEvent(
            kind: .answered, hostSeconds: now, target: target, answer: orientation)
    }

    /// The answers do not come now. A symbol on the screen goes away with an event, and that target is not shown again. The next target waits for a tick.
    mutating func interrupt(at now: Double) -> TargetEvent? {
        guard let target = visible else { return nil }
        visible = nil
        changeAt = now + FixationPlan.pause
        return TargetEvent(kind: .interrupted, hostSeconds: now, target: target)
    }

    /// Ends the session. A symbol on the screen gets an event, so that each `shown` event has the time when its symbol went away.
    mutating func finish(at now: Double) -> TargetEvent? {
        remaining = []
        guard let target = visible else { return nil }
        visible = nil
        return TargetEvent(kind: .ended, hostSeconds: now, target: target)
    }
}

/// The target window must keep the geometry recorded in the session header.
struct FixationDisplay: Equatable {
    let id: UInt32
    let frame: CGRect
    let topInset: Double
    let pixels: CGSize
    let modeID: Int32

    func matches(_ current: Self?, windowDisplay: UInt32?, windowFrame: CGRect) -> Bool {
        current == self && windowDisplay == id && windowFrame == frame
    }
}
