import Foundation
import os

struct TimingSummary {
    var outcomes: [FrameOutcome: Int] = [:]
    /// Milliseconds, p50 and p95 of the last window, by stage name.
    var stages: [(name: String, p50: Double, p95: Double)] = []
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

    func record(captureToHost: Double, copy: Double, enqueue: Double) {
        state.withLock { state in
            for (name, seconds) in [("capture to host", captureToHost), ("copy", copy), ("enqueue", enqueue)] {
                var values = state.samples[name, default: []]
                values.append(seconds * 1000)
                if values.count > Self.window { values.removeFirst(values.count - Self.window) }
                state.samples[name] = values
            }
        }
    }

    func summary() -> TimingSummary {
        let snapshot = state.withLock { $0 }
        let stages = ["capture to host", "copy", "enqueue"].compactMap { name -> (name: String, p50: Double, p95: Double)? in
            guard let sorted = snapshot.samples[name]?.sorted(), !sorted.isEmpty else { return nil }
            return (name, sorted[sorted.count / 2], sorted[min(sorted.count - 1, sorted.count * 95 / 100)])
        }
        return TimingSummary(outcomes: snapshot.outcomes, stages: stages)
    }
}
