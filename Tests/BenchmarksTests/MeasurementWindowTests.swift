import Foundation
import Testing

struct MeasurementWindowTests {
    @Test("Only first client deliveries in the interval affect throughput and gaps")
    func clientBoundaries() {
        let result = ClientWindow(
            published: [1: 9.99, 2: 69.99], received: [1: 10.01, 2: 70.4], interval: 10..<70, window: 60)
        #expect(result.valid)
        #expect(result.counts == [1])
        #expect(abs(result.gap - 59.99) < 1e-9)

        let edges = ClientWindow(
            published: [1: 8, 2: 68], received: [1: 10, 2: 70], interval: 10..<70, window: 60)
        #expect(edges.counts == [1])
        #expect(edges.gap == 60)
    }

    @Test("A frame first received before the window stays a repeat inside it")
    func repeated() {
        var receipts = ClientReceipts<Int>()
        receipts.record(1, at: 9)
        receipts.record(1, at: 10)
        receipts.record(2, at: 11)
        receipts.record(2, at: 12)
        let window = ClientWindow(published: [1: 8, 2: 10], received: receipts.first, interval: 10..<70, window: 60)
        #expect(receipts.repeated == 2)
        #expect(window.counts == [1])
        #expect(window.gap == 59)
    }

    @Test("An invalid measurement and a pattern with no accepted frame fail")
    func exitStatus() {
        for deliveries: [Int64: Double] in [[:], [1: 70.1], [1: 15, 2: 20]] {
            let result = ClientWindow(published: [1: 11], received: deliveries, interval: 10..<70, window: 60)
            #expect(!result.valid)
            #expect(MeasurementReport(text: "", valid: result.valid).exitStatus == 1)
        }
        #expect(MeasurementReport.pattern(accepted: 0, refused: 3).exitStatus == 1)
        #expect(MeasurementReport.pattern(accepted: 1, refused: 0).exitStatus == 0)
        let valid = MeasurementReport(text: "PASS", valid: true)
        #expect(valid.failing(hostOutcomes: [.published: 9, .bypassed: 2, .stale: 1, .sinkFull: 1]).exitStatus == 0)
        for outcome in [FrameOutcome.renderFailed, .poolFull, .colorUnsupported] {
            let failed = valid.failing(hostOutcomes: [.published: 9, outcome: 2])
            #expect(failed.exitStatus == 1 && failed.text.hasSuffix("(render, output pool or color)"))
        }
    }

    @Test("The first frame starts the capture window. The last gap ends at its deadline")
    func captureBoundaries() {
        var window = CaptureWindow(duration: 2)
        window.drop(at: 1)
        #expect(window.end == nil)
        window.append(at: 2, delay: 0.1)
        #expect(window.longestGap == 2)
        window.drop(at: 2.5)
        window.append(at: 2.75, delay: 0.2)
        window.append(at: 4, delay: 0.3)
        window.drop(at: 4)
        #expect(window.arrivals == [2, 2.75])
        #expect(window.delays == [0.1, 0.2])
        #expect(window.dropped == 1)
        #expect(window.longestGap == 1.25)
    }

    @Test("One face can have no usable eye landmarks")
    func faceCounts() throws {
        var samples = EyeObservations()
        samples.failed(EyeMiss.noLandmarks)
        samples.failed(EyeMiss.noFace)
        samples.failed(EyeMiss.manyFaces)
        let points = [CGPoint.zero, CGPoint(x: 10, y: 0)]
        samples.record(try #require(EyeSize(leftEye: points, rightEye: points, leftPupil: .zero, rightPupil: .zero)))
        #expect(samples.frames == 4)
        #expect(samples.oneFace == 2)
        #expect(samples.sizes.count == 1)
        #expect(samples.report(frameSize: .zero).contains("2 with one face, 1 with eye sizes"))
    }

    @Test("The stage times in the window use nearest rank")
    func stageTimes() throws {
        let timings = Timings()
        for index in 1...100 { timings.record([("stage", Double(index) / 1000)]) }
        let stage = try #require(timings.summary().stages.first)
        #expect(stage.p50 == 50)
        #expect(stage.p95 == 95)
    }
}
