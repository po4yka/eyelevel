import CoreMedia
import Foundation
import os

/// One controlled interruption at a time. Only the measurement command can enable this sink.
final class MeasurementStress: FrameSink {
    private struct State {
        var predictions = 0
        var cycles = 0
        var bypassRemaining = 0
        var rejected = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let downstream: any FrameSink
    private let bypass: BypassSwitch

    init(sink: any FrameSink, bypass: BypassSwitch) {
        downstream = sink
        self.bypass = bypass
    }

    /// The generator event runs on the inference queue. The sink event runs after buffer selection.
    func observe(_ stage: String) {
        switch stage {
        case "generator":
            let count = state.withLock { value in
                value.predictions += 1
                if Self.startsBypass(value.predictions) {
                    value.cycles += 1
                    value.bypassRemaining = 30
                }
                return value.predictions
            }
            if count == 330 { Thread.sleep(forTimeInterval: 0.11) }
            if Self.startsBypass(count) { bypass.set(.user, true) }
        case "sink":
            let resume = state.withLock { value in
                guard value.bypassRemaining > 0 else { return false }
                value.bypassRemaining -= 1
                return value.bypassRemaining == 0
            }
            if resume { bypass.set(.user, false) }
        default:
            break
        }
    }

    private static func startsBypass(_ count: Int) -> Bool {
        count == 390 || count == 410 || count == 430
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool {
        let reject = state.withLock { value in
            guard value.predictions == 360, !value.rejected else { return false }
            value.rejected = true
            return true
        }
        return !reject && downstream.enqueue(sampleBuffer)
    }

    func verify(_ outcomes: [FrameOutcome: Int]) throws {
        let snapshot = state.withLock { $0 }
        let allowed: Set<FrameOutcome> = [.published, .bypassed, .replaced, .sinkFull]
        guard snapshot.rejected, snapshot.cycles == 3, snapshot.predictions >= 460, snapshot.bypassRemaining == 0,
            outcomes[.bypassed] == 90, outcomes[.sinkFull] == 1, (outcomes[.replaced] ?? 0) > 0,
            outcomes[.published] == snapshot.predictions - 4, allowed.isSuperset(of: outcomes.keys)
        else { throw LocalFailure("Stress run failed to replace, reject, bypass or resume. Outcomes: \(outcomes)") }
    }
}
