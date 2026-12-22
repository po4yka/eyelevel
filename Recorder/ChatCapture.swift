import Foundation

/// Each launch has its own private directory. A request never selects a process by PID.
struct ChatCapture {
    enum Request { case stop, pause }

    let folder: URL
    private var nextPoll = 0.0

    init(folder: URL) { self.folder = folder }

    var request: Request? {
        let files = FileManager.default
        if files.fileExists(atPath: folder.appendingPathComponent("stop").path) { return .stop }
        if files.fileExists(atPath: folder.appendingPathComponent("pause").path) { return .pause }
        return nil
    }

    mutating func poll(at time: Double) -> Request? {
        guard time >= nextPoll else { return nil }
        nextPoll = time + 0.1
        return request
    }

    func mark(_ name: String) throws {
        try publishRecordingFile(Data(), at: folder.appendingPathComponent(name))
    }

    static func begin(session: URL?) throws -> Self? {
        guard let session, CommandLine.arguments.contains("--chat-control") else { return nil }
        let control = Self(folder: session.deletingLastPathComponent())
        try control.mark("recording")
        return control
    }

    static func checkStart(_ folder: URL) throws {
        if CommandLine.arguments.contains("--chat-control"), Self(folder: folder).request != nil {
            throw RecorderError.file("Recording cancelled before start.")
        }
    }

    struct Summary: Codable {
        let sessionID: UUID
        let frames, eligibleFrames: Int
        let duration: Double
        let missing: [Int]
        let remainingSeconds: Int?
        let recommendation: String
        let restSuggested: Bool
        var conditions: Conditions?

        struct Conditions: Codable {
            let sampledSteps: Int
            let advice: [String: Int]

            init(_ samples: [ConditionSample]) {
                sampledSteps = samples.count
                let reference = samples.first { $0.pose == .level && $0.head != nil }?.head
                var counts = [String: Int]()
                for sample in samples {
                    var messages = Set(sample.lighting?.cues.map(\.advice) ?? [])
                    if let issue = sample.issue { messages.insert(issue) }
                    if let pose = sample.head?.advice(for: sample.pose, relativeTo: reference) {
                        messages.insert(pose)
                    }
                    for message in messages { counts[message, default: 0] += 1 }
                }
                advice = counts
            }
        }

        init(_ report: RecordingReport) {
            sessionID = report.sessionID
            frames = report.frames
            eligibleFrames = report.eligibleFrames
            duration = report.duration
            missing = report.missing
            remainingSeconds = report.remainingSeconds
            restSuggested = RecordingReport.restSuggested(report.visits)
            if !report.usable {
                recommendation = "check_capture_and_repeat"
            } else if missing.isEmpty {
                recommendation = "accept"
            } else if remainingSeconds != nil {
                recommendation = "resume"
            } else if report.visits.contains(where: { $0.outcome == .tooShort }) {
                recommendation = "hold_longer_and_repeat"
            } else {
                recommendation = "repeat_missing"
            }
        }
    }

    func publish(_ report: RecordingReport) async throws {
        var summary = Summary(report)
        if report.usable && report.scenario.split != "test" {
            let stream = folder.appendingPathComponent(report.stream)
            if let samples = try? await ConditionSample.inspect(report, stream: stream) {
                summary.conditions = .init(samples)
            }
        }
        try publishRecordingFile(
            JSONEncoder().encode(summary), at: folder.appendingPathComponent("chat-result.json"))
    }

    /// The target window already runs the AppKit event loop. Return to it while the report is saved.
    func finish(
        plan: RecordingScenario, key: String, completion: @escaping @Sendable (Result<Bool, Error>) -> Void
    ) {
        Task {
            do {
                let report = try RecordingReport.read(folder, plan: plan, cameraKey: key)
                try await publish(report)
                completion(.success(report.usable))
            } catch {
                completion(.failure(error))
            }
        }
    }
}
