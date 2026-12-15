import CoreMedia
import Testing

struct FrameMeasurementTests {
    private let pts = CMTime(value: 9, timescale: 1)

    private func frame(_ timestamp: CMTime, at arrival: Double = 10) -> PublishedFrame {
        PublishedFrame(
            timestamp: timestamp, arrival: arrival, prepared: arrival + 0.01,
            enqueued: arrival + 0.02, gpuSeconds: 0, proxy: nil)
    }

    @Test func duplicatePublication() {
        var run = FrameMeasurement()
        run.publish(frame(pts))
        run.receive(pts, at: 10.1)
        run.publish(frame(CMTime(value: 90, timescale: 10), at: 11))
        let report = run.report(start: 10, end: 70, window: 60)
        #expect(report.exitStatus == 1)
        #expect(!report.text.contains("PASS"))
    }

    @Test func preciseTimestamps() {
        var run = FrameMeasurement()
        let close = CMTime(value: 90_000_001, timescale: 10_000_000)
        let otherEpoch = CMTime(value: 9, timescale: 1, flags: .valid, epoch: 1)
        for timestamp in [pts, close, otherEpoch] {
            run.receive(timestamp, at: 10.1)
            run.publish(frame(timestamp))
        }
        run.receive(CMTime(value: 90, timescale: 10), at: 10.2)
        let report = run.report(start: 10, end: 70, window: 60)
        #expect(report.valid)
        #expect(report.text.contains("window: [3]"))
        #expect(report.text.contains("complete run 1"))
    }

    @Test func invalidOrder() {
        for time in [8, 10.01, .nan] {
            var run = FrameMeasurement()
            run.publish(frame(pts))
            run.receive(pts, at: time)
            #expect(!run.report(start: 8, end: 68, window: 60).valid)
        }
        for invalid in [frame(.invalid), frame(pts, at: 8)] {
            var run = FrameMeasurement()
            run.publish(invalid)
            run.publish(frame(pts))
            run.receive(pts, at: 11)
            #expect(!run.report(start: 8, end: 68, window: 60).valid)
        }
    }

    @Test func absoluteDeadlines() {
        for start in [65535.9, 131071.99] {
            let edge = start + 60
            let times = [edge, start, edge.nextDown, start + 120]
            #expect(FrameStatistics.framesPerWindow(times, start: start, end: edge, window: 60) == [2])
            #expect(FrameStatistics.framesPerWindow(times, start: start, end: edge.nextDown, window: 60).isEmpty)
            #expect(FrameStatistics.framesPerWindow(times, start: start, end: start + 120, window: 60) == [2, 1])
        }
    }

    @Test func endBeforeDrain() {
        var effect = "off"
        let snapshot = WindowSnapshot(effects: effect, conditions: 1) { effect = "on" }
        #expect(snapshot.effects == "off")
        #expect(effect == "on")
    }
}
