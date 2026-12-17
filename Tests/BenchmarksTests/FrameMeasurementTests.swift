import CoreMedia
import Testing

struct FrameMeasurementTests {
    private let pts = CMTime(value: 9, timescale: 1)

    private func frame(_ timestamp: CMTime, at arrival: Double = 10) -> PublishedFrame {
        PublishedFrame(
            timestamp: timestamp, arrival: arrival, prepared: arrival + 0.01,
            enqueued: arrival + 0.02, gpuSeconds: 0, proxy: nil)
    }

    @Test func pairedBudget() {
        var run = FrameMeasurement()
        let calls = ProxyTimes(copies: 0.002, estimator: 0.004, generator: 0.008, validation: 0.001)
        run.publish(
            PublishedFrame(timestamp: pts, arrival: 9.07, prepared: 9.09, enqueued: 9.091, gpuSeconds: 0, proxy: calls))
        run.receive(pts, at: 9.10, publication: 9.095)
        let report = run.report(start: 9, end: 10, window: 60)
        #expect(report.valid)
        #expect(report.text.contains("callback to extension publication: 25.00"))
        #expect(report.text.contains("publication age less both proxy calls: 83.00"))
    }

    @Test func sourceFrames() {
        var run = FrameMeasurement()
        var source = frame(pts, at: 9.2)
        source.source = true
        run.publish(source)
        run.publish(
            PublishedFrame(
                timestamp: CMTime(value: 93, timescale: 10), arrival: 9.5, prepared: 9.54, enqueued: 9.55,
                gpuSeconds: 0, proxy: nil))
        run.receive(CMTime(value: 93, timescale: 10), at: 9.6)
        let corrected = run.report(start: 9, end: 10, window: 60).text
        #expect(corrected.contains("published by the host 2, received by the client with the same timestamp 1"))
        #expect(corrected.contains("published frames that did not reach the client: 1"))
        #expect(corrected.contains("without a matching notification: 1"))
        #expect(corrected.contains("stage times use the 1 corrected frames of the window; left out: 1 published"))
        #expect(corrected.contains("capture callback to finished output buffer: 40.00 / 40.00"))
        let bypass = run.report(start: 9, end: 10, window: 60, bypass: true).text
        #expect(bypass.contains("left out: 1 corrected frames"))
        #expect(bypass.contains("capture callback to finished output buffer: 10.00 / 10.00"))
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

    @Test func allCaptures() {
        var run = FrameMeasurement(capacity: 1)
        run.capture(pts, at: 9.5)
        run.capture(pts, at: 10)
        run.publish(frame(pts))
        run.receive(pts, at: 10.1)
        run.capture(CMTime(value: 10, timescale: 1), at: 12)
        run.capture(CMTime(value: 11, timescale: 1), at: 15)
        let report = run.report(start: 10, end: 15, window: 5)
        #expect(report.valid)
        #expect(report.text.contains("capture before scheduling (all 2 callbacks): 1000.00 / 2000.00"))
        #expect(report.text.contains("capture callbacks or a window edge: 3000.00 ms"))
        #expect(report.text.contains("capture timestamp to capture callback: 1000.00 / 1000.00"))
        run.capture(.invalid, at: 13)
        #expect(!run.report(start: 10, end: 15, window: 5).valid)
    }

    @Test func clientDrops() {
        var run = FrameMeasurement()
        for index in 0..<5 {
            run.publish(frame(CMTime(value: Int64(index), timescale: 1), at: 10 + Double(index)))
        }
        run.drop(.zero, reason: .other)
        run.receive(.zero, at: 10.1)
        run.drop(CMTime(value: 1, timescale: 1), reason: .late)
        run.drop(CMTime(value: 2, timescale: 2), reason: .other)
        run.drop(CMTime(value: 2, timescale: 1), reason: .discontinuity)
        run.drop(CMTime(value: 3, timescale: 1, flags: .valid, epoch: 1), reason: .late)
        run.drop(CMTime(value: 4, timescale: 1), reason: .buffers)
        let report = run.report(start: 10, end: 14, window: 4)
        #expect(report.valid)
        #expect(report.text.contains("published frames that did not reach the client: 3"))
        #expect(report.text.contains("notifications: 2 (late 1, buffers 0, discontinuity 1, other 0)"))
        #expect(report.text.contains("without a matching notification: 1"))
        let details = report.text.split(separator: "\n").filter { $0.hasPrefix("missing receipt at") }
        #expect(details.count == 3)
        #expect(details.first?.contains("+1.000 s, capture age 10000.00 ms, callback to sink 20.00 ms, late") == true)
        #expect(details.last?.hasSuffix("no notification") == true)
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
