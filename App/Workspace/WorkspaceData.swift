import Foundation

enum Destination: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case live = "Live Camera"
    case record = "Record"
    case sessions = "Sessions"
    case coverage = "Coverage"
    case player = "Player"
    case detectors = "Detectors"
    case accuracy = "Accuracy"
    case settings = "Settings"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .live: "video"
        case .record: "record.circle"
        case .sessions: "film.stack"
        case .coverage: "circle.grid.3x3"
        case .player: "play.rectangle"
        case .detectors: "eye"
        case .accuracy: "scope"
        case .settings: "gearshape"
        }
    }
}

struct CoverageKey: Hashable {
    let setup, camera: String?
    let split: String
    let scenario: RecordingScenario.Name
    let lighting: String?
}

struct CoverageCell: Decodable {
    enum Status { case missing, partial, complete }
    let task, pose: String
    let target: [Double]?
    let visits, requiredVisits, missingVisits, missingDays, frames, sessions: Int
    let seconds: Double
    let days: [String]
    let quality: [String: Int]?

    func roundsNeeded(on day: String?) -> Int {
        let newDay = missingDays > 0 && !(day.map(days.contains) ?? false) ? 1 : 0
        return max(newDay, missingVisits - (missingDays - newDay))
    }

    var status: Status {
        if missingVisits == 0 && missingDays == 0 { return .complete }
        return visits == 0 ? .missing : .partial
    }

    func matches(_ step: ScenarioStep) -> Bool {
        guard task == step.task.rawValue, pose == step.pose.rawValue else { return false }
        if !step.task.showsTarget { return target == nil }
        guard let target, target.count == 2 else { return false }
        return abs(target[0] - step.target.x) < 1e-9 && abs(target[1] - step.target.y) < 1e-9
    }

    func validate(goal: CoverageGroup) throws {
        guard visits >= 0, frames >= visits, seconds >= 0, sessions >= days.count, sessions <= visits,
            (visits == 0) == days.isEmpty, days.count == Set(days).count,
            requiredVisits == goal.visits, missingVisits == max(0, goal.visits - visits),
            missingDays == max(0, goal.days - days.count), quality?.values.contains(where: { $0 < 0 }) != true
        else { throw CocoaError(.fileReadCorruptFile) }
    }
}

struct CoverageGroup: Decodable {
    let scenario: RecordingScenario.Name
    let split: String
    let visits, days, coveredCells, missingCells: Int
    let lighting: String?
    let cells: [CoverageCell]

    func targetRounds(on day: String?) -> Int {
        min(10, cells.map { $0.roundsNeeded(on: day) }.max() ?? 0)
    }

    var firstGap: Int { cells.firstIndex { $0.status != .complete } ?? 0 }

    func validate() throws {
        let plan = try RecordingScenario.make(name: scenario, seed: 1, split: split, rounds: 1)
        guard days > 0, visits >= days, cells.count == plan.steps.count,
            coveredCells == cells.count(where: { $0.status == .complete }),
            missingCells == cells.count - coveredCells
        else { throw CocoaError(.fileReadCorruptFile) }
        var remaining = plan.steps
        for cell in cells {
            try cell.validate(goal: self)
            guard let i = remaining.firstIndex(where: cell.matches) else { throw CocoaError(.fileReadCorruptFile) }
            remaining.remove(at: i)
        }
    }

    func missingPlan(_ action: SessionReport.Suggestion, on day: String) throws -> SessionPlan {
        var result = SessionPlan(name: scenario, split: split, seed: action.seed, rounds: action.rounds)
        guard action.canRecordToday, action.scenario == scenario, action.split == split, action.lighting == lighting,
            let plan = result.scenario
        else { throw CocoaError(.fileReadCorruptFile) }
        var needed = cells.map { $0.roundsNeeded(on: day) }
        var indices = [Int]()
        for (index, step) in plan.steps.enumerated() {
            guard let i = cells.firstIndex(where: { $0.matches(step) }), needed[i] > 0 else { continue }
            indices.append(index)
            needed[i] -= 1
        }
        guard !indices.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        result.sourceSteps = indices
        return result
    }
}

struct CoverageSetup: Decodable {
    struct Configuration: Decodable {
        let mode, zoom: String
        let position: String?
        let placement: CameraPlacement?
        let distanceMm: Double?
        let calibrated, screenMeasured: Bool
    }

    let setup, camera: String?
    let configuration: Configuration?
    let groups: [CoverageGroup]

    private enum CodingKeys: CodingKey { case setup, camera, groups }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        setup = try fields.decodeIfPresent(String.self, forKey: .setup)
        camera = try fields.decodeIfPresent(String.self, forKey: .camera)
        groups = try fields.decode([CoverageGroup].self, forKey: .groups)
        configuration = setup == nil ? nil : try Configuration(from: decoder)
    }

    func key(_ group: CoverageGroup) -> CoverageKey {
        CoverageKey(
            setup: setup, camera: camera, split: group.split, scenario: group.scenario, lighting: group.lighting)
    }
}

struct SessionReport: Decodable {
    struct Session: Decodable {
        let session, day, split, scenario: String
        let frames: Int
        let excluded: [String]
    }

    struct Suggestion: Decodable, Equatable {
        let scenario: RecordingScenario.Name
        let split: String
        let seed: UInt32
        let rounds, suggestedSeconds: Int
        let canRecordToday: Bool
        let lighting, camera, setup: String?
        let missingCells: Int

        var key: CoverageKey {
            CoverageKey(setup: setup, camera: camera, split: split, scenario: scenario, lighting: lighting)
        }
    }

    let requiredCells, coveredCells: Int
    let sessions: [Session]
    let setups: [CoverageSetup]
    let actions: [Suggestion]
    let next: Suggestion?
    let day: String

    func recommendation(on date: String, stale: Bool) -> Suggestion? {
        guard !stale, date == day, let next, next.canRecordToday else { return nil }
        return next
    }

    func validate() throws {
        guard requiredCells > 0, (0...requiredCells).contains(coveredCells),
            sessions.allSatisfy({ $0.frames >= 0 }), (next == nil) == (coveredCells == requiredCells)
        else { throw CocoaError(.fileReadCorruptFile) }
        var total = 0
        var covered = 0
        var expected = [CoverageKey: CoverageGroup]()
        for device in setups {
            guard (device.configuration?.distanceMm ?? 1) > 0,
                device.configuration?.placement?.valid(for: device.configuration?.position) != false,
                !device.groups.isEmpty
            else { throw CocoaError(.fileReadCorruptFile) }
            for group in device.groups {
                try group.validate()
                let key = device.key(group)
                guard expected[key] == nil else { throw CocoaError(.fileReadCorruptFile) }
                expected[key] = group
                total += group.cells.count
                covered += group.coveredCells
            }
        }
        guard requiredCells == total, coveredCells == covered, next == actions.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for action in actions {
            guard action.missingCells > 0, let group = expected.removeValue(forKey: action.key),
                group.missingCells == action.missingCells,
                action.rounds == group.targetRounds(on: action.canRecordToday ? day : nil),
                (1...10).contains(action.rounds), (1...86400).contains(action.suggestedSeconds)
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard expected.values.allSatisfy({ $0.missingCells == 0 }) else { throw CocoaError(.fileReadCorruptFile) }
    }
}

enum WorkspaceReport: Sendable {
    case coverage(SessionReport)
    case accuracy(AccuracyReport)

    static func read(_ url: URL) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let limit = 32 * 1024 * 1024
            guard let data = try file.read(upToCount: limit + 1), data.count <= limit else {
                throw CocoaError(.fileReadTooLarge)
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            if let report = try? decoder.decode(SessionReport.self, from: data) {
                try report.validate()
                return Self.coverage(report)
            }
            let report = try decoder.decode(AccuracyReport.self, from: data)
            try report.validate()
            return Self.accuracy(report)
        }.value
    }
}

struct SessionPlan {
    var name = RecordingScenario.Name.grid
    var split = "train"
    var seed: UInt32 = 1
    var rounds = 1
    var sourceSteps: [Int]?

    var scenario: RecordingScenario? {
        try? RecordingScenario.make(name: name, seed: seed, split: split, rounds: rounds, sourceSteps: sourceSteps)
    }

    var options: [String] {
        var args = [name.rawValue, "--split", split, "--seed", String(seed), "--rounds", String(rounds)]
        if let sourceSteps { args += ["--repeat-steps", sourceSteps.map(String.init).joined(separator: ",")] }
        return args
    }

    var suggestedSeconds: Int {
        let duration =
            scenario?.steps.reduce(30.0) { $0 + $1.duration + FixationPlan.pause + ($1.seconds > 0 ? 5 : 0) } ?? 0
        return Int(ceil(duration))
    }
}
