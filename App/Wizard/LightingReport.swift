import Foundation

struct LightingReport: Codable, Sendable {
    struct Statistic: Codable, Sendable {
        private(set) var count = 0
        private(set) var mean = 0.0
        private(set) var low = Double.infinity
        private(set) var high = -Double.infinity

        mutating func add(_ value: Double) {
            count += 1
            mean += (value - mean) / Double(count)
            low = min(low, value)
            high = max(high, value)
        }
    }

    private(set) var attempts = 0
    private(set) var stream: String?
    private var metrics = [String: Statistic]()
    private var warnings = [String: Int]()

    subscript(_ metric: LightingSample.Metric) -> Statistic? { metrics[metric.rawValue] }
    func count(_ cue: LightingSample.Cue) -> Int { warnings[cue.rawValue] ?? 0 }

    mutating func add(_ sample: LightingSample?, stream path: String) {
        if stream == nil { stream = path }
        guard path == stream else { return }
        attempts += 1
        guard let sample else { return }
        for (key, value) in sample.values { metrics[key.rawValue, default: Statistic()].add(value) }
        for cue in sample.cues { warnings[cue.rawValue, default: 0] += 1 }
    }

    private struct File: Codable {
        let version: Int
        let sessionID: UUID
        let cameraKey: String
        let lighting: LightingReport
    }

    static let filename = "lighting-report.json"

    private func valid(for report: RecordingReport) -> Bool {
        guard report.usable, report.scenario.split != "test", stream == report.stream,
            attempts > 0, attempts <= report.frames, let scenes = self[.scene]?.count, scenes > 0, scenes <= attempts
        else { return false }
        return metrics.allSatisfy { name, stat in
            guard let metric = LightingSample.Metric(rawValue: name) else { return false }
            return stat.count >= 1 && stat.count <= scenes && stat.low <= stat.mean && stat.mean <= stat.high
                && metric.range.contains(stat.low) && metric.range.contains(stat.high)
        } && warnings.allSatisfy { LightingSample.Cue(rawValue: $0.key) != nil && (1...scenes).contains($0.value) }
    }

    func save(for report: RecordingReport, in folder: URL) throws {
        guard valid(for: report) else { throw LocalFailure("Invalid lighting report.") }
        let file = File(version: 1, sessionID: report.sessionID, cameraKey: report.cameraKey, lighting: self)
        let data = try JSONEncoder().encode(file)
        let handle = try createRecordingFile(folder.appendingPathComponent(Self.filename))
        try handle.write(contentsOf: data)
        try closeRecordingFile(handle)
    }

    static func read(for report: RecordingReport, in folder: URL) throws -> Self {
        guard report.usable, report.scenario.split != "test" else { throw LocalFailure("Invalid lighting report.") }
        let data = try CameraMetadata.readFile(folder.appendingPathComponent(filename))
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.version == 1, file.sessionID == report.sessionID, file.cameraKey == report.cameraKey,
            file.lighting.valid(for: report)
        else { throw LocalFailure("Invalid lighting report.") }
        return file.lighting
    }
}

extension LightingSample.Metric {
    var range: ClosedRange<Double> {
        switch self {
        case .leftDark, .rightDark, .leftBright, .rightBright, .shadows, .highlights, .faceShadows, .faceHighlights:
            0...1
        case .horizontal, .vertical, .redMinusBlue: -255...255
        case .leftDetail, .rightDetail: 0...1020
        default: 0...255
        }
    }
}
