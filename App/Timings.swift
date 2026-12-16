import Foundation
import os

struct TimingSummary {
    var outcomes: [FrameOutcome: Int] = [:]
    /// Milliseconds, p50 and p95 of the last window, by stage name.
    struct Stage {
        let name: String
        let p50: Double
        let p95: Double
        let p99: Double
        let maximum: Double
        let first: Double
        let count: Int
    }
    var stages: [Stage] = []

    static func report(_ stages: [Stage]) -> String {
        let rows = stages.map { stage in
            String(
                format: "%@ (%d) %.3f / %.3f / %.3f / %.3f / %.3f", stage.name, stage.count,
                stage.first, stage.p50, stage.p95, stage.p99, stage.maximum)
        }
        return (["ms first / p50 / p95 / p99 / max (last 900 per stage)"] + rows).joined(separator: "\n")
    }
}

/// Frame counters and stage durations of the last frames. The capture queue writes, the UI reads.
final class Timings: Sendable {
    private let observed: (@Sendable (String) -> Void)?
    init(observed: (@Sendable (String) -> Void)? = nil) { self.observed = observed }

    private struct State {
        var outcomes: [FrameOutcome: Int] = [:]
        var error: String?
        var first: [String: Double] = [:]
        var counts: [String: Int] = [:]
        var samples: [String: [Double]] = [:]
    }

    /// 30 seconds at 30 FPS when no frame is dropped.
    private static let window = 900
    private let state = OSAllocatedUnfairLock(initialState: State())

    var error: String? { state.withLock { $0.error } }
    func fail(_ reason: String) { state.withLock { if $0.error == nil { $0.error = reason } } }

    var completed: Int { state.withLock { $0.outcomes.values.reduce(0, +) } }

    func count(_ outcome: FrameOutcome) {
        state.withLock { $0.outcomes[outcome, default: 0] += 1 }
    }

    func record(_ stages: [(String, Double)]) {
        state.withLock { state in
            for (name, seconds) in stages {
                guard seconds.isFinite, seconds >= 0 else { continue }
                let index = state.counts[name, default: 0]
                state.counts[name] = index + 1
                if index == 0 { state.first[name] = seconds * 1000 }
                if index < Self.window {
                    state.samples[name, default: []].append(seconds * 1000)
                } else {
                    state.samples[name]?[index % Self.window] = seconds * 1000
                }
            }
        }
        if let observed { for (name, _) in stages { observed(name) } }
    }

    func summary() -> TimingSummary {
        let snapshot = state.withLock { $0 }
        let stages = snapshot.samples.keys.sorted().compactMap { name -> TimingSummary.Stage? in
            guard let values = snapshot.samples[name],
                let p50 = FrameStatistics.percentile(values, 0.5),
                let p95 = FrameStatistics.percentile(values, 0.95),
                let p99 = FrameStatistics.percentile(values, 0.99), let maximum = values.max(),
                let first = snapshot.first[name], let count = snapshot.counts[name]
            else { return nil }
            return TimingSummary.Stage(
                name: name, p50: p50, p95: p95, p99: p99, maximum: maximum, first: first, count: count)
        }
        return TimingSummary(outcomes: snapshot.outcomes, stages: stages)
    }
}
