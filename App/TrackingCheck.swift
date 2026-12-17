import Foundation

enum TrackingCheck {
    static func run(_ arguments: [String], mode: PlayerMode = .tracking) -> Never {
        Task {
            do {
                let stream = mode == .reliability && arguments.contains("--stream")
                let paths = arguments.filter { $0 != "--frames" && $0 != "--sample" && (!stream || $0 != "--stream") }
                guard !paths.isEmpty else { throw LocalFailure("Supply a movie or recording.") }
                for path in paths {
                    try await scan(
                        URL(fileURLWithPath: path), mode: stream ? .geometryQuality : mode,
                        frames: arguments.contains("--frames"),
                        sample: arguments.contains("--sample"))
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        dispatchMain()
    }

    private struct Row: Encodable {
        let version = 2
        let session: String
        let camera: String
        let index: Int
        let pts: Int64
        let scale: Int32
        let tracking: TrackingReport
        let reliability: ReliabilityReport?
        let geometryQuality: ReliabilityReport?
    }

    private static func scan(_ url: URL, mode: PlayerMode, frames: Bool, sample: Bool) async throws {
        let engine = PlayerEngine()
        let timeline = try await engine.open(url)
        let session = timeline.sessionID?.uuidString ?? url.deletingPathExtension().lastPathComponent
        let camera = timeline.sessionID == nil ? "video" : (timeline.metadata?.mode.cameraKey ?? url.lastPathComponent)
        let encoder = JSONEncoder()
        let starts = (0...4).map { max(0, timeline.times.count - 48) * $0 / 4 }
        var stats = TrackingStatistics()
        for i in timeline.times.indices {
            if sample && !starts.contains(where: { i >= $0 && i < $0 + 48 }) { continue }
            let result = try await engine.frame(i, mode: mode)
            guard let report = result.tracking else { throw LocalFailure("Missing tracking report.") }
            if frames {
                let time = timeline.times[i]
                var data = try encoder.encode(
                    Row(
                        session: session, camera: camera, index: i,
                        pts: time.value, scale: time.timescale, tracking: report,
                        reliability: mode == .reliability ? result.reliability : nil,
                        geometryQuality: mode == .geometryQuality ? result.reliability : nil))
                data.append(10)
                try FileHandle.standardOutput.write(contentsOf: data)
            } else {
                stats.append(report, reliability: result.reliability, milliseconds: result.processMS)
            }
        }
        if !frames { print(stats.summary) }
    }
}

private struct TrackingStatistics {
    var verdicts = [String: Int]()
    var issues = [String: Int]()
    var total = 0
    var vision = 0
    var flow = 0
    var acquired = 0
    var recovered = 0
    var losses = [String: Int]()
    var comparisons = 0
    var offsets = RecentMeasurements()
    var times = RecentMeasurements()

    mutating func append(_ report: TrackingReport, reliability: ReliabilityReport?, milliseconds: Double) {
        if let reliability {
            if reliability.faces != nil { comparisons += 1 }
            verdicts[reliability.verdict.rawValue, default: 0] += 1
            for issue in reliability.faults + reliability.warnings { issues[issue.rawValue, default: 0] += 1 }
        }
        total += 1
        if report.vision { vision += 1 }
        if report.phase == .acquired { acquired += 1 }
        if report.phase == .reacquired { recovered += 1 }
        if let loss = report.reason { losses[loss.rawValue, default: 0] += 1 }
        if report.support != nil, let offset = report.offset {
            offsets.append(offset)
            flow += 1
        }
        times.append(milliseconds)
    }

    var summary: String {
        "Frames \(total), flow \(flow), acquired \(acquired), recovered \(recovered), tracker Vision \(vision), comparison Vision \(comparisons), "
            + "lost \(losses), last 4096 samples per metric, offset px p50/p95 \(offsets.distribution), processing ms p50/p95 \(times.distribution)"
            + (verdicts.isEmpty ? "" : ", verdicts \(verdicts), issues \(issues)")
    }
}
