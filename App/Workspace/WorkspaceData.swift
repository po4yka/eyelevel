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

struct SessionReport: Decodable {
    struct Session: Decodable {
        let session, day, split, scenario: String
        let frames: Int
        let excluded: [String]
    }

    struct Suggestion: Decodable {
        let scenario: RecordingScenario.Name
        let split: String
        let seed: UInt32
        let rounds, suggestedSeconds: Int
        let canRecordToday: Bool
        let lighting, camera, setup: String?
    }

    let requiredCells, coveredCells: Int
    let sessions: [Session]
    let next: Suggestion?
    let day: String

    func validate() throws {
        guard requiredCells > 0, (0...requiredCells).contains(coveredCells),
            sessions.allSatisfy({ $0.frames >= 0 }), (next == nil) == (coveredCells == requiredCells)
        else { throw CocoaError(.fileReadCorruptFile) }
        if let next {
            _ = try RecordingScenario.make(name: next.scenario, seed: next.seed, split: next.split, rounds: next.rounds)
            guard (1...86400).contains(next.suggestedSeconds) else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
}

struct AccuracyReport: Decodable {
    struct Stats: Decodable {
        let median, p95: Double
    }
    struct Result: Decodable {
        let frames: Int
        let screenPx, directionDeg: Stats?
    }
    struct Pooled: Decodable {
        let eligibleFrames: Int
        let binocular, right, left: Result
    }
    let pooled: Pooled
    let instrument: Bool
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
            let scores = report.pooled
            guard scores.eligibleFrames >= 0,
                [scores.left, scores.right, scores.binocular].allSatisfy({
                    (0...scores.eligibleFrames).contains($0.frames)
                })
            else { throw CocoaError(.fileReadCorruptFile) }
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
