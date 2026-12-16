import CoreMedia
import Testing

struct FrameMeasurementTests {
    private let pts = CMTime(value: 9, timescale: 1)

    private func frame(_ timestamp: CMTime, at arrival: Double = 10) -> PublishedFrame {
        PublishedFrame(
            timestamp: timestamp, arrival: arrival, prepared: arrival + 0.01,
            enqueued: arrival + 0.02, gpuSeconds: 0, proxy: nil)
    }

    @Test func captureStart() {
        var run = FrameMeasurement()
        run.publish(frame(CMTime(value: 11, timescale: 1), at: 11.01))
        run.publish(frame(pts, at: 9.2))
        run.publish(frame(CMTime(value: 10, timescale: 1), at: 10.05))
        run.receive(CMTime(value: 11, timescale: 1), at: 11.2)
        let report = run.report(start: 11.01, end: 71.01, window: 60)
        #expect(report.valid)
        #expect(report.text.contains("first published capture to callback 200.00 ms"))
        #expect(report.text.contains("warm-up capture to callback (ms p50/p95/p99/max): 50.00 / 200.00"))
        #expect(report.text.contains("capture timestamp to capture callback: 10.00"))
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

extension FrameMeasurementTests {
    @Test func publication() throws {
        let buffer = try LocalBuffers(size: .hd).take()
        let sample = try LocalBuffers.sample(buffer, at: pts, duration: VirtualCamera.frameDuration)
        #expect(PublicationTime.read(sample) == nil)
        PublicationTime.stamp(sample, nanoseconds: 10_050_000_000)
        var run = FrameMeasurement()
        run.publish(frame(pts))
        run.receive(pts, at: 10.1, publication: PublicationTime.read(sample))
        let report = run.report(start: 10, end: 70, window: 60)
        #expect(report.valid && report.text.contains("extension publication to client: 50.00"))
        var missing = FrameMeasurement()
        missing.publish(frame(pts))
        missing.receive(pts, at: 10.1)
        #expect(missing.report(start: 10, end: 70, window: 60).text.contains("publication unavailable"))
        for invalid in [Double.nan, 10.001, 10.2] {
            var broken = FrameMeasurement()
            broken.publish(frame(pts))
            broken.receive(pts, at: 10.1, publication: invalid)
            #expect(!broken.report(start: 10, end: 70, window: 60).valid)
        }
        var window = PublicationWindow()
        for _ in 0..<899 { #expect(window.add(pts, now: 9_010_000_000) == nil) }
        #expect(window.add(pts, now: 9_010_000_000)?.contains("10.000/10.000") == true)
    }
}
