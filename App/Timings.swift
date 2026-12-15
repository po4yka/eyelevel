import Foundation
import os

struct TimingSummary {
    var outcomes: [FrameOutcome: Int] = [:]
    /// Milliseconds, p50 and p95 of the last window, by stage name.
    struct Stage {
        let name: String
        let p50: Double
        let p95: Double
    }
    var stages: [Stage] = []
}

/// Frame counters and stage durations of the last frames. The capture queue writes, the UI reads.
final class Timings: Sendable {
    private struct State {
        var outcomes: [FrameOutcome: Int] = [:]
        var samples: [String: [Double]] = [:]
    }

    /// 30 seconds at 30 FPS when no frame is dropped.
    private static let window = 900
    private let state = OSAllocatedUnfairLock(initialState: State())

    func count(_ outcome: FrameOutcome) {
        state.withLock { $0.outcomes[outcome, default: 0] += 1 }
    }

    func record(_ stages: [(String, Double)]) {
        state.withLock { state in
            for (name, seconds) in stages {
                var values = state.samples[name, default: []]
                values.append(seconds * 1000)
                if values.count > Self.window { values.removeFirst(values.count - Self.window) }
                state.samples[name] = values
            }
        }
    }

    func summary() -> TimingSummary {
        let snapshot = state.withLock { $0 }
        let stages = snapshot.samples.keys.sorted().compactMap { name -> TimingSummary.Stage? in
            guard let values = snapshot.samples[name],
                let p50 = FrameStatistics.percentile(values, 0.5),
                let p95 = FrameStatistics.percentile(values, 0.95)
            else { return nil }
            return TimingSummary.Stage(name: name, p50: p50, p95: p95)
        }
        return TimingSummary(outcomes: snapshot.outcomes, stages: stages)
    }
}
