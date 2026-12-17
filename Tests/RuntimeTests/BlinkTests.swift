import CoreMedia
import Foundation
import Testing

struct BlinkTests {
    private func trace(_ values: [Double], rate: Double = 30, input: BlinkDetector.Input = .measurements)
        -> [BlinkReading]
    {
        var detector = BlinkDetector(input: input)
        return values.enumerated().map { index, value in
            detector.update(LidPair(value, value), index: index, time: Double(index) / rate)
        }
    }

    @Test(arguments: [24.0, 30.0, 60.0])
    func confirmOnReopening(rate: Double) throws {
        let rows = trace([0.3, 0.3, 0.15, 0.04, 0.12, 0.27, 0.3], rate: rate)
        #expect(rows.map(\.phase) == [.acquiring, .open, .closing, .closed, .reopening, .reopening, .open])
        #expect(rows.compactMap(\.event).count == 1)
        let event = try #require(rows[5].event)
        #expect(event.onset == 2 && event.peak == 3 && event.offset == 5)
        #expect(abs(event.duration - 3 / rate) < 0.00001)
        #expect(abs(event.depth - (1 - 0.04 / 0.3)) < 0.00001)
    }

    @Test func distinctProfilesAndDoubleBlink() {
        let partial = [0.3, 0.15, 0.14, 0.29]
        #expect(trace(partial).last?.event == nil)
        #expect(trace(partial, input: .vision).last?.event != nil)
        let pair = [0.3, 0.05, 0.04, 0.29, 0.3, 0.3]
        #expect(trace(pair + pair).compactMap(\.event).count == 2)
        #expect(trace([0.3, 0.04, 0.3], rate: 60).last?.event == nil)
    }

    @Test func rejectNonBlinks() {
        let held = trace([0.3] + Array(repeating: 0.03, count: 24) + [0.3])
        #expect(held[20].phase == .prolonged)
        #expect(held.compactMap(\.event).isEmpty)
        #expect(trace((0...40).map { 0.32 - Double($0) * 0.005 }).compactMap(\.event).isEmpty)
        var detector = BlinkDetector(input: .vision)
        _ = detector.update(LidPair(0.3, 0.3), index: 0, time: 0)
        let wink = detector.update(LidPair(0.03, 0.3), index: 1, time: 0.03)
        #expect(wink.phase == .asymmetric)
        #expect(detector.update(LidPair(0.3, 0.3), index: 2, time: 0.06).event == nil)
    }

    @Test func discardIncompleteEvents() {
        var detector = BlinkDetector(input: .measurements)
        let open = LidPair(0.3, 0.3)
        _ = detector.update(open, index: 0, time: 0)
        let closing = detector.update(LidPair(0.04, 0.04), index: 1, time: 0.03)
        #expect(closing.event == nil)
        for (index, time, reset) in [(2, 0.03, false), (2, 0.2, false), (4, 0.06, false), (2, 0.06, true)] {
            var copy = detector
            #expect(copy.update(open, index: index, time: time, reset: reset).phase == .acquiring)
        }
        for invalid in [nil, LidPair(.nan, 0), LidPair(0, -1)] {
            var copy = detector
            #expect(copy.update(invalid, index: 2, time: 0.06).phase == .unavailable)
            #expect(copy.update(open, index: 3, time: 0.09).phase == .acquiring)
        }
    }

    @Test func contoursUseEyeAxis() throws {
        func eye(_ x: Double, _ gap: Double) -> [CGPoint] {
            [
                CGPoint(x: x, y: 0), CGPoint(x: x + 10, y: gap), CGPoint(x: x + 20, y: 0),
                CGPoint(x: x + 10, y: -gap),
            ].map { $0.applying(CGAffineTransform(rotationAngle: 0.42).scaledBy(x: 2, y: 2)) }
        }
        let result = try #require(LidPair.measure([eye(60, 1), eye(0, 3)]))
        #expect(abs(result.right - 0.3) < 0.00001)
        #expect(abs(result.left - 0.1) < 0.00001)
        #expect(LidPair.measure([eye(60, 1)]) == nil)
    }

    @Test func matchBothBoundariesOnce() {
        let truth = BlinkInterval(start: 0, end: 0.1)
        let extra = BlinkInterval(start: 0.06, end: 0.12)
        let score = BlinkComparison(detected: [.init(start: 0, end: 0.05), extra], reference: [truth])
        #expect(score.matches == 1 && score.extra == 1 && score.missed == 0)
        #expect(score.precision == 0.5 && score.recall == 1)
        #expect(BlinkComparison(detected: [.init(start: 0, end: 0.167)], reference: [truth]).matches == 0)
        #expect(BlinkComparison(detected: [.init(start: 0.067, end: 0.1)], reference: [truth]).matches == 0)
        #expect(BlinkComparison(detected: [], reference: []).f1 == nil)
    }

    @Test func ignoreAuxiliaryDecisions() throws {
        let values = [0.3, 0.12, 0.03, 0.3]
        let labels = try values.map { opening in
            var row = [
                "face": "True", "horizontal": "unknown", "vertical": "unknown",
                "gap_before": "False", "blink_id": "0",
            ]
            for side in ["right_", "left_"] {
                row[side + "valid"] = "True"
                row[side + "iris_reliable"] = "False"
                row[side + "opening_ratio"] = String(opening)
                for key in ["x0", "y0"] { row[side + key] = "0" }
                for key in ["x1", "y1"] { row[side + key] = "20" }
            }
            return try PlayerLabel(row: row)
        }
        let times = values.indices.map { CMTime(value: Int64($0), timescale: 30) }
        let timeline = try PlayerTimeline(times: times, labels: labels)
        let track = try BlinkTrack.measured(timeline)
        #expect(track.events.count == 1)
        #expect(track.comparison(timeline)?.extra == 1)
    }

    @Test func resetAtTimestampGap() throws {
        let times = [0, 1, 2, 4, 5].map { CMTime(value: $0, timescale: 30) }
        let timeline = try PlayerTimeline(times: times)
        var track = BlinkTrack(input: .vision)
        for value in [0.3, 0.1, 0.03, 0.3, 0.3] {
            track.append(LidPair(value, value), timeline: timeline)
        }
        #expect(track.events.isEmpty)
        #expect(track.readings[3].phase == .acquiring)
        #expect(track.comparison(timeline) == nil)
    }

    @Test func openAtProlongedBoundary() {
        for count in 13...15 {
            let readings = trace([0.3, 0.3] + Array(repeating: 0.02, count: count) + [0.3])
            #expect(readings.last?.phase == (count == 13 ? .reopening : .open))
            #expect((readings.last?.event != nil) == (count == 13))
        }
    }

    @Test func recoverOpenReference() {
        let values = [0.5, 0.5] + Array(repeating: 0.04, count: 20) + [0.24, 0.24, 0.06, 0.06, 0.24]
        let result = trace(values, input: .vision)
        #expect(result[20].phase == .prolonged)
        #expect(result[22].phase == .open)
        #expect(result[23].closure?.mean == 0)
        #expect(result.compactMap(\.event).map(\.onset) == [24])
        let invalid = trace([0.3, 0.75, 0.3], input: .vision)
        #expect(invalid.map(\.phase) == [.acquiring, .unavailable, .acquiring])
    }

    @Test func reopenBelowClearThreshold() {
        let narrow = trace(
            [0.3, 0.3] + Array(repeating: 0.04, count: 20) + Array(repeating: 0.2, count: 4), input: .vision)
        #expect(narrow[20].phase == .prolonged)
        #expect(narrow[22].phase == .open)
        // A gap that Vision leaves between closed lids is not a reopening.
        let closed = trace(
            [0.3, 0.3] + Array(repeating: 0.14, count: 20) + Array(repeating: 0.2, count: 4), input: .vision)
        #expect(closed.last?.phase == .prolonged)
    }

    @Test func rejectRelativeDropInOpenEyes() {
        let high = trace([0.5, 0.5, 0.23, 0.21, 0.49], input: .vision)
        #expect(high.compactMap(\.event).isEmpty)
        let narrow = trace([0.17, 0.04, 0.05, 0.17])
        #expect(narrow.compactMap(\.event).isEmpty)
        let partial = trace([0.3, 0.16, 0.147, 0.18, 0.26], input: .vision)
        #expect(partial.last?.event?.peak == 2)
    }
}
