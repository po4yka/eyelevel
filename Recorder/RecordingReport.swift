import Foundation

/// A snapshot of the capture and the exact visits in one guided plan.
struct RecordingReport: Codable, Equatable {
    enum Outcome: String, Codable {
        case correct, completed, wrong, timeout, interrupted, ended, missing, tooShort, truncated

        var accepted: Bool { self == .correct || self == .completed }
    }

    struct Visit: Codable, Equatable {
        let sourceIndex: Int
        var outcome: Outcome
        let correctAnswer: Bool
        var frames = 0
        var eligible = 0
        var first: Double?
        var last: Double?
    }

    static let filename = "recording-report.json"
    static let settle = 0.3
    let version: Int
    let sessionID: UUID
    let stream: String
    let started: String
    let cameraKey: String
    let scenario: RecordingScenario
    let duration: Double
    let frames, failed, dropped, gaps, changes: Int
    let longestInterval: Double
    let presentationP95MS: Double?
    let visits: [Visit]
    var remainingSeconds: Int?

    var intact: Bool { frames > 0 && failed == 0 }
    var continuous: Bool { frames > 1 && dropped == 0 && gaps == 0 && changes == 0 }
    var usable: Bool { intact && continuous }
    var missing: [Int] {
        visits.compactMap { usable && $0.outcome.accepted ? nil : $0.sourceIndex }
    }
    static func restSuggested(_ visits: [Visit]) -> Bool {
        let responses = visits.filter { [.correct, .wrong, .timeout].contains($0.outcome) }.suffix(5)
        return responses.count == 5 && responses.count(where: { $0.outcome != .correct }) >= 3
    }
    var correct: Int { visits.count(where: \.correctAnswer) }
    var fixations: Int { usable ? visits.count { $0.outcome == .correct } : 0 }
    var eligibleFrames: Int { usable ? visits.reduce(0) { $0 + $1.eligible } : 0 }

    var hasValidCounts: Bool {
        var remaining = frames
        for visit in visits {
            guard visit.eligible >= 0, visit.frames >= visit.eligible, visit.frames <= remaining,
                visit.outcome.accepted == (visit.eligible > 0)
            else { return false }
            remaining -= visit.frames
        }
        return true
    }

    static func verify(_ directory: URL, plan: RecordingScenario, folder: URL) throws -> FrameStreamReader.Report {
        let (result, report) = try rebuild(directory, plan: plan, folder: folder)
        let url = folder.appendingPathComponent(filename)
        try JSONEncoder().encode(result).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return report
    }

    func check(_ directory: URL) throws -> FrameStreamReader.Report {
        let session = directory.deletingLastPathComponent()
        let folder = stream.contains("/") ? session.deletingLastPathComponent() : session
        let (snapshot, report) = try Self.rebuild(directory, plan: scenario, folder: folder)
        guard snapshot == self else { throw RecorderError.file("Recording report differs from the stream.") }
        return report
    }

    private static func rebuild(_ directory: URL, plan: RecordingScenario, folder: URL) throws
        -> (Self, FrameStreamReader.Report)
    {
        let log = try TargetLog.read(directory: directory.deletingLastPathComponent())
        guard log.session.scenario == plan else { throw RecorderError.file("Recorded plan differs from request.") }
        var scan = VisitScan(plan: plan, events: log.events)
        let report = try FrameStreamReader(directory: directory).verify { entry, _ in
            try Task.checkCancellation()
            if let frame = entry.frame {
                scan.observe(Double(frame.presentationValue) / Double(frame.presentationTimescale))
            }
            if let end = entry.end, end.targetsSHA256 != log.digest {
                throw RecorderError.file("Target log changed during verification.")
            }
        }
        guard let metadata = report.metadata, metadata.sessionID == log.session.sessionID else {
            throw RecorderError.file("Missing camera identity for report.")
        }
        let delays = log.events.compactMap(\.timing).map { ($0.presentedSeconds - $0.requestedSeconds) * 1000 }
        let relative = directory.pathComponents.dropFirst(folder.pathComponents.count).joined(separator: "/")
        let result = Self(
            version: 1, sessionID: metadata.sessionID, stream: relative, started: metadata.started,
            cameraKey: metadata.mode.cameraKey, scenario: plan, duration: report.quality.span,
            frames: report.frames, failed: report.failed, dropped: report.dropped, gaps: report.quality.gaps,
            changes: report.quality.changes, longestInterval: report.quality.longest,
            presentationP95MS: FrameStatistics.percentile(delays, 0.95), visits: scan.finish(),
            remainingSeconds: metadata.remainingSeconds)
        return (result, report)
    }

    static func read(_ folder: URL, plan: RecordingScenario, cameraID: String) throws -> Self {
        try read(folder, plan: plan, cameraKey: CameraModeKey.key(cameraID))
    }

    static func read(_ folder: URL, plan: RecordingScenario, cameraKey: String, direct: Bool = false) throws -> Self {
        let url = folder.appendingPathComponent(filename)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 1_048_577), data.count <= 1_048_576 else {
            throw RecorderError.file("Missing or oversized recording report.")
        }
        let report = try JSONDecoder().decode(Self.self, from: data)
        let stream = folder.appendingPathComponent(report.stream)
        let parts = report.stream.components(separatedBy: "/")
        guard report.version == 1, report.hasValidCounts, report.scenario == plan, report.cameraKey == cameraKey,
            report.visits.map(\.sourceIndex) == (plan.sourceSteps ?? Array(plan.steps.indices)),
            parts.count == (direct ? 1 : 2), parts.allSatisfy({ !["", ".", ".."].contains($0) }),
            stream.resolvingSymlinksInPath().path == stream.path
        else { throw RecorderError.file("Unexpected report or stream.") }
        let metadata = try JSONDecoder().decode(
            CameraMetadata.self,
            from: CameraMetadata.readFile(stream.appendingPathComponent(CameraMetadata.file)))
        guard report.remainingSeconds == metadata.remainingSeconds, report.sessionID == metadata.sessionID,
            report.started == metadata.started,
            metadata.mode.cameraKey == report.cameraKey
        else {
            throw RecorderError.file("Report session mismatch.")
        }
        return report
    }
}

/// Traverse the ordered target intervals during the existing checksum pass. No frame array is retained.
struct VisitScan {
    private let events: [TargetEvent]
    private var index = 0
    private var visits: [RecordingReport.Visit]

    init(plan: RecordingScenario?, events: [TargetEvent]) {
        self.events = events
        visits = (0..<(plan?.steps.count ?? events.count / 2)).map { i in
            let stop = 2 * i + 1 < events.count ? events[2 * i + 1] : nil
            let outcome: RecordingReport.Outcome =
                switch stop?.kind {
                case .answered: stop?.isCorrect == true ? .correct : .wrong
                case .completed: .completed
                case .timeout: .timeout
                case .interrupted: .interrupted
                case .ended: .ended
                default: .missing
                }
            return RecordingReport.Visit(
                sourceIndex: plan?.sourceSteps?[i] ?? i, outcome: outcome, correctAnswer: outcome == .correct)
        }
    }

    mutating func observe(_ time: Double) {
        while index * 2 + 1 < events.count && time >= events[index * 2 + 1].hostSeconds { index += 1 }
        guard index * 2 + 1 < events.count, let start = events[index * 2].timing?.presentedSeconds, time >= start else {
            return
        }
        visits[index].frames += 1
        let outcome = visits[index].outcome
        guard outcome == .completed || (outcome == .correct && time >= start + RecordingReport.settle) else { return }
        visits[index].eligible += 1
        if visits[index].first == nil { visits[index].first = time }
        visits[index].last = time
    }

    mutating func finish() -> [RecordingReport.Visit] {
        for i in visits.indices where visits[i].outcome.accepted {
            guard let first = visits[i].first, let last = visits[i].last,
                let start = events[2 * i].timing?.presentedSeconds
            else {
                visits[i].outcome = .tooShort
                continue
            }
            if visits[i].outcome == .completed, first - start > 0.1 || events[2 * i + 1].hostSeconds - last > 0.1 {
                visits[i].outcome = .truncated
            }
            if !visits[i].outcome.accepted { visits[i].eligible = 0 }
        }
        return visits
    }
}
