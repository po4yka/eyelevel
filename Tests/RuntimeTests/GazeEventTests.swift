import Foundation
import Testing

struct GazeEventTests {
    private func frame(_ i: Int, _ right: Double?, _ left: Double?, reset: Bool = false, fps: Double = 30)
        -> GazeStabilizer.Frame
    {
        func eye(_ value: Double?) -> GazeStabilizer.Eye? {
            value.map { .init(point: CGPoint(x: $0, y: 0.5), quality: 0.9) }
        }
        return .init(time: Double(i) / fps, reset: reset, right: eye(right), left: eye(left))
    }

    @Test func fixationAndLanding() throws {
        var detector = GazeEventDetector(width: 800, height: 600)
        for i in 0..<6 {
            let x = i.isMultiple(of: 2) ? 0.195 : 0.205
            let reading = detector.update(frame(i, x, x), index: i)
            if i < 3 { #expect(reading.event == nil) }
            if i >= 3 {
                let event = try #require(reading.event)
                #expect(event.kind == .fixation && event.first == 0 && event.last == i)
                #expect(abs(event.spread - 8) < 1e-6)
                if i == 5 { #expect(abs(event.center.x - 160) < 1e-6) }
            }
        }
        #expect(detector.update(frame(6, 0.5, 0.5), index: 6).phase == .moving)
        #expect(detector.update(frame(7, 0.8, 0.8), index: 7).event == nil)
        let landed = detector.update(frame(8, 0.8, 0.8), index: 8)
        let event = try #require(landed.event)
        #expect(event.kind == .saccade && event.first == 5 && event.last == 7)
        #expect(abs(event.duration - 2.0 / 30) < 1e-9)
        #expect(abs(event.amplitude - 476) < 1e-6)
        #expect(abs(event.peak - 7200) < 1e-6)
        _ = detector.update(frame(9, 0.8, 0.8), index: 9)
        #expect(detector.update(frame(10, 0.8, 0.8), index: 10).event?.first == 7)
    }

    @Test func captureIntervals() {
        for fps in [24, 30, 60] {
            var detector = GazeEventDetector(width: 1920, height: 1080)
            let n = Int(ceil(Double(fps) * 0.1))
            for i in 0...n {
                let reading = detector.update(frame(i, 0.1, 0.1, fps: Double(fps)), index: i)
                #expect((reading.phase == .fixation) == (i == n))
            }
            let shift = frame(n + 1, 0.6, 0.6, fps: Double(fps))
            #expect(detector.update(shift, index: n + 1).event == nil)
            let landing = frame(n + 2, 0.6, 0.6, fps: Double(fps))
            #expect(detector.update(landing, index: n + 2).phase == .saccade)
        }
    }

    @Test func lossAndDiscontinuity() {
        for gap in [
            frame(2, nil, 0.7), frame(2, nil, nil), frame(2, 0.7, 0.7, reset: true),
            frame(1, 0.7, 0.7), frame(0, 0.7, 0.7), frame(9, 0.7, 0.7), frame(2, .nan, 0.7),
        ] {
            var detector = GazeEventDetector(width: 800, height: 600)
            _ = detector.update(frame(0, 0.1, 0.1), index: 0)
            _ = detector.update(frame(1, 0.7, 0.7), index: 1)
            #expect(detector.update(gap, index: 2).event == nil)
            #expect(detector.update(frame(3, 0.7, 0.7), index: 3).event == nil)
        }
    }

    @Test func opposingEyeMotion() {
        var detector = GazeEventDetector(width: 800, height: 600)
        for i in 0..<10 {
            let x = Double(i) * 0.025
            let result = detector.update(frame(i, 0.5 + x, 0.5 - x), index: i)
            #expect(result.event == nil)
        }
    }

    @Test func alternatingEyeMotion() {
        var detector = GazeEventDetector(width: 1920, height: 1080)
        let shifts = [0.0, 0.028, -0.028, 0.028, -0.028, 0.028]
        for (i, shift) in shifts.enumerated() {
            let sample = frame(i, 0.5 + shift, 0.5 - shift)
            #expect(detector.update(sample, index: i).event == nil)
        }
        for i in 6...8 {
            let result = detector.update(frame(i, 0.528, 0.472), index: i)
            #expect((result.phase == .fixation) == (i == 8))
        }
    }

    @Test func rejectSpikesAndPursuit() {
        for trace in [
            [0.1, 0.9, 0.1, 0.1], [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.7],
            [0.1, 0.12, 0.14, 0.16, 0.18, 0.2, 0.22],
        ] {
            var detector = GazeEventDetector(width: 800, height: 600)
            for (i, x) in trace.enumerated() {
                #expect(detector.update(frame(i, x, x), index: i).event == nil)
            }
        }
        var detector = GazeEventDetector(width: 800, height: 600)
        _ = detector.update(frame(0, 0.2, 0.2), index: 0)
        _ = detector.update(frame(1, 0.8, 0.2), index: 1)
        #expect(detector.update(frame(2, 0.8, 0.2), index: 2).event == nil)
    }
}
