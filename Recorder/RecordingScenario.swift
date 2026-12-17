import Foundation

/// A step specifies an instruction. It does not establish that the user followed it.
struct ScenarioStep: Codable, Equatable {
    enum Task: String, Codable {
        case fixate, camera, speak, blink, open, squint, hand, cup, microphone, hair, free

        var showsRing: Bool { [.fixate, .open, .blink, .squint].contains(self) }

        var instruction: String {
            switch self {
            case .fixate: "Look at each ring. Hold your gaze. Press the arrow for the gap."
            case .camera: "Look into the camera lens. Blink naturally."
            case .speak: "Look into the camera lens and speak naturally."
            case .blink: "Look at the ring and blink naturally."
            case .open: "Look at the ring and hold your eyes open."
            case .squint: "Look at the ring and gently squint."
            case .hand: "Move your hand in front of your eyes, then lower it."
            case .cup: "Lift a cup near your eyes, then lower it."
            case .microphone: "Move a microphone in front of your eyes, then lower it."
            case .hair: "Move hair across your eyes, then move it away."
            case .free: "Look around naturally. Do not follow a target."
            }
        }
    }

    enum Pose: String, Codable {
        case level, left, right, up, down, natural
        var instruction: String {
            switch self {
            case .level: "Keep your head level."
            case .left: "Turn your head slightly left."
            case .right: "Turn your head slightly right."
            case .up: "Tilt your head slightly up."
            case .down: "Tilt your head slightly down."
            case .natural: "Move your head naturally."
            }
        }
    }

    let block: Int
    let task: Task
    let pose: Pose
    let seconds: Int
    let target: FixationTarget

    var duration: Double { task == .fixate ? FixationPlan.timeout : Double(seconds) }
}

struct RecordingScenario: Codable, Equatable {
    enum Name: String, Codable, CaseIterable {
        case pilot, grid, fine, head, eyelids, camera, occlusions, free

        var splits: [String] {
            switch self {
            case .fine: ["evaluator"]
            case .camera, .eyelids: ["train"]
            case .free: ["test"]
            case .occlusions: ["train", "validation", "test"]
            case .pilot, .grid, .head: ["train", "validation", "test", "evaluator"]
            }
        }
    }

    let version: Int
    let name: Name
    let seed: UInt32
    let split: String
    let rounds: Int
    let steps: [ScenarioStep]
    var sourceSteps: [Int]?

    var minimumSeconds: Double {
        steps.reduce(0) { $0 + Double($1.seconds) + FixationPlan.pause }
    }

    static func make(name: Name, seed: UInt32, split: String, rounds: Int, sourceSteps: [Int]? = nil) throws -> Self {
        guard name.splits.contains(split), (1...10).contains(rounds) else {
            throw RecorderError.file("invalid split or rounds for \(name.rawValue)")
        }
        var builder = ScenarioBuilder(state: UInt64(seed))
        for _ in 0..<rounds { builder.add(name) }
        let full = Self(version: 1, name: name, seed: seed, split: split, rounds: rounds, steps: builder.steps)
        guard let sourceSteps else { return full }
        return try full.subset(sourceSteps)
    }

    private func subset(_ indices: [Int]) throws -> Self {
        guard !indices.isEmpty, indices.count <= steps.count else { throw RecorderError.file("invalid repeat size") }
        var selected = [ScenarioStep]()
        var block = 0
        var previous = -1
        for index in indices {
            guard index > previous, steps.indices.contains(index) else {
                throw RecorderError.file("invalid repeat order")
            }
            let step = steps[index]
            if previous < 0 || steps[previous].block != step.block { block += 1 }
            let target = FixationTarget(
                index: selected.count, x: step.target.x, y: step.target.y,
                orientation: step.target.orientation)
            selected.append(
                ScenarioStep(block: block, task: step.task, pose: step.pose, seconds: step.seconds, target: target))
            previous = index
        }
        return Self(
            version: 2, name: name, seed: seed, split: split, rounds: rounds, steps: selected, sourceSteps: indices)
    }

    static func parse(_ arguments: [String], flag: String = "--scenario") throws -> Self? {
        let flags = [flag, "--repeat-steps", "--seed", "--rounds", "--split", "--targets"]
        guard !arguments.contains(where: { argument in flags.contains { argument.hasPrefix($0 + "=") } })
        else { throw RecorderError.file("separate each scenario option and its value with a space") }
        func option(_ key: String) throws -> String? {
            guard let index = arguments.firstIndex(of: key) else { return nil }
            guard arguments.lastIndex(of: key) == index, let value = arguments.dropFirst(index + 1).first,
                !value.hasPrefix("--")
            else { throw RecorderError.file("invalid \(key)") }
            return value
        }
        guard let value = try option(flag) else {
            guard !arguments.contains(where: { ["--seed", "--rounds", "--split", "--repeat-steps"].contains($0) })
            else {
                throw RecorderError.file("use --scenario with scenario options")
            }
            return nil
        }
        guard !arguments.contains("--targets"), let name = Name(rawValue: value),
            let split = try option("--split"), let seed = try UInt32(option("--seed") ?? "1"),
            let rounds = try Int(option("--rounds") ?? "1")
        else {
            throw RecorderError.file("use a scenario with --split, optional --seed and --rounds, without --targets")
        }
        let indices = try option("--repeat-steps").map { raw in
            try raw.split(separator: ",", omittingEmptySubsequences: false).map { text in
                guard let index = Int(text), String(index) == text else {
                    throw RecorderError.file("invalid repeat index")
                }
                return index
            }
        }
        return try make(name: name, seed: seed, split: split, rounds: rounds, sourceSteps: indices)
    }

    func validate() throws {
        guard self == (try Self.make(name: name, seed: seed, split: split, rounds: rounds, sourceSteps: sourceSteps))
        else {
            throw RecorderError.file("scenario does not match its version and seed")
        }
    }
}

/// SplitMix64 and an explicit shuffle keep the order stable across Swift releases.
private struct ScenarioBuilder {
    var state: UInt64
    var steps: [ScenarioStep] = []
    var block = 0

    mutating func draw(_ upper: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(upper))
    }

    mutating func add(_ name: RecordingScenario.Name) {
        switch name {
        case .pilot: grid([0.05, 0.5, 0.95], pose: .level)
        case .grid: grid(FixationPlan.positions, pose: .level)
        case .fine:
            grid([0.47, 0.5, 0.53], pose: .level, center: 0.08)
            grid([0.47, 0.5, 0.53], pose: .level, center: 0.5)
        case .head:
            for pose in [ScenarioStep.Pose.level, .left, .right, .down, .up] { grid([0.05, 0.5, 0.95], pose: pose) }
        case .eyelids:
            eyelids()
        case .camera:
            for pose in [ScenarioStep.Pose.level, .left, .right, .down, .up, .natural] {
                timed(.camera, pose, 20)
                timed(.speak, pose, 10)
            }
        case .occlusions:
            timed(.hand, .natural, 8)
            timed(.cup, .natural, 8)
            timed(.microphone, .natural, 8)
            timed(.hair, .natural, 8)
        case .free: timed(.free, .natural, 60)
        }
    }

    mutating func eyelids() {
        for pose in [ScenarioStep.Pose.level, .down, .up] {
            for y in FixationPlan.positions {
                for task in [ScenarioStep.Task.open, .blink, .squint] { timed(task, pose, 3, y: y) }
            }
        }
    }

    mutating func grid(_ positions: [Double], pose: ScenarioStep.Pose, center: Double? = nil) {
        block += 1
        let rows = center.map { [$0 - 0.03, $0, $0 + 0.03] } ?? positions
        var points = rows.flatMap { y in positions.map { ($0, y) } }
        for i in points.indices.reversed() { points.swapAt(i, draw(i + 1)) }
        for (x, y) in points {
            let side = Orientation.allCases[draw(4)]
            let target = FixationTarget(index: steps.count, x: x, y: y, orientation: side)
            steps.append(ScenarioStep(block: block, task: .fixate, pose: pose, seconds: 0, target: target))
        }
    }

    mutating func timed(_ task: ScenarioStep.Task, _ pose: ScenarioStep.Pose, _ seconds: Int, y: Double = 0.5) {
        block += 1
        let target = FixationTarget(index: steps.count, x: 0.5, y: y, orientation: .up)
        steps.append(ScenarioStep(block: block, task: task, pose: pose, seconds: seconds, target: target))
    }
}
