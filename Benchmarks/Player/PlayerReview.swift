import CoreMedia
import Foundation

/// Frame ranges are half open. The stop is the key or timer decision, not the later display change.
struct PlayerVisit: Sendable {
    let visit: RecordingReport.Visit
    let step: ScenarioStep?
    let target: FixationTarget
    let answer: Orientation?
    let start, stop, displayDelay: Double
    let range: Range<Int>
    let eligible: Range<Int>

    static func index(_ log: TargetLog.Contents, times: [CMTime]) throws -> [Self] {
        let plan = log.session.scenario
        var scan = VisitScan(plan: plan, events: log.events)
        for time in times {
            try Task.checkCancellation()
            scan.observe(time.seconds)
        }
        let results = scan.finish()
        return try (0..<(log.events.count / 2)).map { i in
            let onset = log.events[i * 2]
            let end = log.events[i * 2 + 1]
            guard let timing = onset.timing else { throw LocalFailure("Missing target onset.") }
            let first = times.firstFrame(at: timing.presentedSeconds)
            let limit = times.firstFrame(at: end.hostSeconds)
            let result = results[i]
            let eligible = result.outcome.accepted ? result.first.map { times.firstFrame(at: $0) } : nil
            return Self(
                visit: result, step: plan?.steps[i], target: onset.target, answer: end.answer,
                start: timing.presentedSeconds, stop: end.hostSeconds,
                displayDelay: timing.presentedSeconds - timing.requestedSeconds,
                range: first..<max(first, limit), eligible: (eligible ?? limit)..<limit)
        }
    }
}

extension Array where Element == CMTime {
    fileprivate func firstFrame(at seconds: Double) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].seconds < seconds { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

extension PlayerTimeline {
    func visit(at frame: Int) -> PlayerVisit? {
        var low = 0
        var high = targets.count
        while low < high {
            let mid = (low + high) / 2
            if targets[mid].range.upperBound <= frame { low = mid + 1 } else { high = mid }
        }
        guard low < targets.count, targets[low].range.contains(frame) else { return nil }
        return targets[low]
    }

    func nearest(to elapsedSeconds: Double) -> Int {
        let next = times.firstFrame(at: times[0].seconds + elapsedSeconds)
        if next == 0 { return 0 }
        if next == times.count { return next - 1 }
        return elapsedSeconds - elapsed(next - 1) <= elapsed(next) - elapsedSeconds ? next - 1 : next
    }
}

struct ReviewScan: Sendable {
    struct Sample: Sendable {
        let verdict: ReliabilityReport.Verdict
        let issues: [ReliabilityReport.Issue]
        let blink: BlinkPhase
    }

    private(set) var samples = [Sample]()
    private(set) var issues = [Int]()
    private(set) var losses = [Int]()
    private(set) var transitions = [Int]()
    private(set) var unreliable = 0
    private(set) var review = 0

    mutating func append(_ report: ReliabilityReport) {
        let index = samples.count
        let previous = samples.last
        let sample = Sample(verdict: report.verdict, issues: report.faults + report.warnings, blink: report.blink)
        if previous?.verdict != sample.verdict {
            transitions.append(index)
            if sample.verdict != .reliable { issues.append(index) }
        }
        if sample.issues.contains(.trackingLoss), previous?.issues.contains(.trackingLoss) != true {
            losses.append(index)
        }
        if sample.verdict == .unreliable { unreliable += 1 }
        if sample.verdict == .review { review += 1 }
        samples.append(sample)
    }
}

extension PlayerEngine {
    func scanQuality(_ timeline: PlayerTimeline, progress: @Sendable (Int) async -> Void = { _ in })
        async throws -> ReviewScan
    {
        let inspector = PlayerReliability()
        var scan = ReviewScan()
        do {
            for i in timeline.times.indices {
                try Task.checkCancellation()
                let source = try await frame(i, mode: .source)
                let result = try await inspector.inspect(source, timeline: timeline)
                guard let report = result.reliability else { throw LocalFailure("Missing frame assessment.") }
                scan.append(report)
                if i.isMultiple(of: 8) { await progress(i + 1) }
            }
        } catch {
            await inspector.close()
            throw error
        }
        await inspector.close()
        return scan
    }
}
