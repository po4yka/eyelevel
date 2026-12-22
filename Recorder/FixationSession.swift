import Foundation

/// The direction to match with an arrow key.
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

/// The displayed cue is independent of the stored random orientation for timed tasks.
struct FixationSymbol: Equatable {
    let target: FixationTarget
    let directional: Bool
}

/// A change of what the screen shows, or an answer of the user. `answered`, `timeout`, `interrupted`, and `ended` remove the symbol.
struct TargetEvent: Codable, Equatable {
    enum Kind: String, Codable {
        /// `interrupted`: the window lost the keyboard with the symbol on the screen. `ended`: the recording ended with the symbol on the screen.
        case shown, answered, timeout, interrupted, ended, completed
    }

    let kind: Kind
    /// The time of the control decision or key press. The drawable confirms the transition separately.
    let hostSeconds: Double
    let target: FixationTarget
    var answer: Orientation?
    var timing: TargetTiming?
    var captureCutoffSeconds: Double?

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
    let scenario: RecordingScenario?
    private var releasedBlock = 0
    private(set) var needsAnswerReminder = false

    var prompt: ScenarioStep? {
        guard visible == nil, let step = nextStep, step.block != releasedBlock else { return nil }
        return step
    }

    mutating func pauseAfterStep() { releasedBlock = 0 }

    mutating func resume(at time: Double) {
        guard let prompt else { return }
        needsAnswerReminder = false
        releasedBlock = prompt.block
        startPause(at: time)
    }

    private var nextStep: ScenarioStep? {
        guard let index = remaining.first?.index else { return nil }
        return scenario?.steps[index]
    }
    var activeStep: ScenarioStep? {
        guard let visible else { return nil }
        return scenario?.steps[visible.index]
    }
    var symbol: FixationSymbol? {
        guard let visible, activeStep?.task.showsTarget != false else { return nil }
        return FixationSymbol(target: visible, directional: (activeStep?.task ?? .fixate) == .fixate)
    }
    private var duration: Double { activeStep?.duration ?? FixationPlan.timeout }
    private var remaining: ArraySlice<FixationTarget>
    /// With a symbol: the time of the timeout. Without a symbol: the time to show the next one.
    private var changeAt: Double
    private var shownAt = 0.0

    var isFinished: Bool { visible == nil && remaining.isEmpty }

    init(targets: [FixationTarget], start: Double, scenario: RecordingScenario? = nil) {
        self.scenario = scenario
        remaining = (scenario?.steps.map(\.target) ?? targets)[...]
        changeAt = start + FixationPlan.pause
    }

    mutating func startPause(at time: Double) { changeAt = time + FixationPlan.pause }

    /// Rebase the next deadline only after the display reports the change.
    mutating func presented(_ event: TargetEvent, at time: Double) {
        if event.kind == .timeout, scenario?.split == "train", !isFinished {
            needsAnswerReminder = true
            pauseAfterStep()
        }
        if event.kind == .shown {
            shownAt = time
            changeAt = time + duration
        } else {
            changeAt = time + FixationPlan.pause
        }
    }

    /// Without a stored camera frame (`capturing` is false), no target appears: a target that ends before the first frame makes the recording invalid.
    mutating func tick(at now: Double, capturing: Bool = true) -> TargetEvent? {
        guard prompt == nil, now >= changeAt, capturing || visible != nil else { return nil }
        if let target = visible {
            let timed = (activeStep?.seconds ?? 0) > 0
            visible = nil
            changeAt = now + FixationPlan.pause
            return TargetEvent(kind: timed ? .completed : .timeout, hostSeconds: now, target: target)
        }
        guard let next = remaining.popFirst() else { return nil }
        visible = next
        shownAt = now
        changeAt = now + duration
        return TargetEvent(kind: .shown, hostSeconds: now, target: next)
    }

    /// An answer without a symbol on the screen has no event.
    mutating func answer(_ orientation: Orientation, at now: Double) -> TargetEvent? {
        guard (activeStep?.seconds ?? 0) == 0, let target = visible, now >= shownAt else { return nil }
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
    mutating func finish(at now: Double, cutoff: Double) -> TargetEvent? {
        remaining = []
        guard let target = visible else { return nil }
        visible = nil
        return TargetEvent(kind: .ended, hostSeconds: now, target: target, captureCutoffSeconds: cutoff)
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
