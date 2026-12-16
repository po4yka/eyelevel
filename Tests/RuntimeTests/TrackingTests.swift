import CoreMedia
import Foundation
import Testing
import simd

struct TrackingTests {
    private let anchors = EyeAnchors(first: ImagePoint(68, 64), second: ImagePoint(188, 64))

    private func texture(_ dx: Int, _ dy: Int, blink: Bool = false) throws -> EyePlane {
        var pixels = [Int16](repeating: 0, count: 256 * 128)
        for i in pixels.indices {
            let x = Double(i % 256 - dx)
            let y = Double(i / 256 - dy)
            let signal = 32 * sin(x * 0.27 + y * 0.2) + 40 * cos(y * 0.41 - x * 0.08)
            let detail = 35 * sin(x * y * 0.002 + x * 0.23)
            pixels[i] = blink && abs(y - 64) < 10 ? 0 : Int16(120 + signal + detail)
        }
        return try #require(EyePlane(pixels: pixels))
    }

    @Test func motionAcrossBlink() throws {
        let previous = try texture(0, 0)
        let next = try texture(5, -3, blink: true)
        let flow = try #require(previous.flow(to: next))
        let measured = flow.apply(anchors)
        #expect(measured.offset(from: anchors.mapPoints { $0 + ImagePoint(5, -3) }) < 0.8)
        let blank = try #require(EyePlane(pixels: Array(repeating: 90, count: 256 * 128)))
        #expect(previous.flow(to: blank) == nil)
    }

    @Test func rejectOutliersAndUnilateralMotion() throws {
        func transform(_ p: ImagePoint) -> ImagePoint {
            ImagePoint(p.x * 1.02 - p.y * 0.04, p.y * 1.02 + p.x * 0.04) + ImagePoint(2, -4)
        }
        let points = [
            ImagePoint(40, 30), ImagePoint(75, 45), ImagePoint(94, 85),
            ImagePoint(160, 30), ImagePoint(180, 64), ImagePoint(190, 92),
        ]
        var matches = points.map { EyeFlow.Match(from: $0, to: transform($0), score: 0.98) }
        matches.append(.init(from: ImagePoint(45, 66), to: ImagePoint(48, 40), score: 0.99))
        let flow = try #require(EyeFlow(matches))
        #expect(flow.support == 6)
        #expect(flow.apply(anchors).offset(from: anchors.mapPoints(transform)) < 1e-6)
        #expect(EyeFlow(matches.filter { $0.from.x < 128 } + matches.prefix(2)) == nil)
    }

    @Test func delayedDriftAndBoundedHistory() throws {
        let camera = NormalizationCamera.estimate(width: 400, height: 200)
        var track = EyeTrajectory()
        track.accept(anchors, index: 0, time: 0)
        let moved = anchors.mapPoints { $0 + ImagePoint(6, 0) }
        track.accept(moved, index: 1, time: 0.03)
        let prediction = try #require(track.prediction(at: 0.06))
        #expect(prediction.first.x > moved.first.x)
        #expect(track.prediction(at: 0.2) == nil)
        let check = try #require(try track.correction([moved], index: 0, camera: camera))
        #expect(abs(check.1 - 0.05) < 1e-6)
        #expect(abs(check.0.first.x - 3) < 1e-6)
        let jump = anchors.mapPoints { $0 + ImagePoint(21, 0) }
        #expect(throws: TrackLoss.drift) { try track.correction([jump], index: 0, camera: camera) }
        for i in 2...8 { track.accept(moved, index: i, time: Double(i) * 0.03) }
        #expect(try track.correction([jump], index: 0, camera: camera) == nil)
        track.lose()
        #expect(track.prediction(at: 0.25) == nil)
        #expect(track.lastKnown?.first == moved.first)
    }

    @Test func requireBothEyesNearSelection() throws {
        let camera = NormalizationCamera.estimate(width: 400, height: 200)
        let rolled = EyeAnchors(first: ImagePoint(114, 42), second: ImagePoint(248, 106))
        #expect(rolled.offset(from: anchors) > 0.55 * anchors.span)
        #expect(throws: TrackLoss.displaced) {
            try EyeTrajectory.select([rolled], near: anchors, camera: camera)
        }
        let tiny = EyeAnchors(first: ImagePoint(114, 42), second: ImagePoint(154, 52))
        #expect(throws: TrackLoss.displaced) { try EyeTrajectory.select([tiny], near: anchors, camera: camera) }
    }

    @Test func isolatedRecoveryCannotWalkToAnotherFace() throws {
        var track = EyeTrajectory()
        track.accept(anchors, index: 0, time: 0)
        track.lose()
        let smaller = EyeAnchors(first: ImagePoint(68, 64), second: ImagePoint(156, 64))
        track.accept(smaller, index: 2, time: 0.06)
        track.lose()
        #expect(track.lastKnown?.second == anchors.second)
        let falsePair = EyeAnchors(first: ImagePoint(68, 64), second: ImagePoint(132, 64))
        let camera = NormalizationCamera.estimate(width: 400, height: 200)
        #expect(throws: TrackLoss.displaced) {
            try EyeTrajectory.select([falsePair], near: track.lastKnown, camera: camera)
        }
        for i in 4...6 { track.accept(smaller, index: i, time: Double(i) / 30) }
        #expect(track.lastKnown?.second == smaller.second)
    }

    @Test func avoidFaceSwitch() throws {
        let camera = NormalizationCamera.estimate(width: 400, height: 200)
        let nearby = anchors.mapPoints { $0 + ImagePoint(12, 3) }
        let other = anchors.mapPoints { $0 + ImagePoint(120, 0) }
        let small = EyeAnchors(first: ImagePoint(174, 73), second: ImagePoint(225, 73))
        let first = try EyeTrajectory.select([small, anchors], near: nil, camera: camera)
        #expect(first.first == anchors.first)
        #expect(throws: TrackLoss.ambiguous) {
            try EyeTrajectory.select([nearby, anchors], near: first, camera: camera)
        }
        #expect(throws: TrackLoss.displaced) { try EyeTrajectory.select([other], near: first, camera: camera) }
        #expect(throws: TrackLoss.missing) { try EyeTrajectory.select([], near: first, camera: camera) }
        #expect(try EyeTrajectory.select([other, nearby], near: first, camera: camera).first == nearby.first)
    }

    private func image(blank: Bool = false) throws -> CGImage {
        let data = try texture(0, 0).pixels.map { blank ? UInt8(100) : UInt8($0) }
        let provider = try #require(CGDataProvider(data: Data(data) as CFData))
        return try #require(
            CGImage(
                width: 256, height: 128, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 256,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func lossRecoveryAndSeek() async throws {
        let timeline = try PlayerTimeline(times: (0...12).map { CMTime(value: Int64($0), timescale: 30) })
        let frame = try image()
        let pair = anchors
        let tracker = PlayerTracking { _, prior in prior == nil ? [pair] : [] }
        let initial = try await tracker.process(frame, index: 0, timeline: timeline)
        #expect(initial.report.phase == .acquired)
        for i in 1...10 {
            let step = try await tracker.process(frame, index: i, timeline: timeline)
            #expect(step.report.phase == (i == 10 ? .keyframe : .tracked))
            #expect(step.report.vision == (i == 8))
        }
        let loss = try await tracker.process(image(blank: true), index: 11, timeline: timeline)
        #expect(loss.report.phase == .lost)
        #expect(loss.report.measured == nil && loss.image == nil)
        let absent = try await tracker.process(frame, index: 12, timeline: timeline)
        #expect(absent.report.reason == .missing)
        let seek = try await tracker.process(frame, index: 1, timeline: timeline)
        #expect(seek.report.phase == .acquired)
    }

    @Test func reacquireAfterGap() async throws {
        let timeline = try PlayerTimeline(times: (0...2).map { CMTime(value: Int64($0), timescale: 30) }, gaps: [2])
        let pair = anchors
        let tracker = PlayerTracking { _, _ in [pair] }
        let frame = try image()
        _ = try await tracker.process(frame, index: 0, timeline: timeline)
        _ = try await tracker.process(image(blank: true), index: 1, timeline: timeline)
        let recovered = try await tracker.process(frame, index: 2, timeline: timeline)
        #expect(recovered.report.phase == .reacquired)
        #expect(recovered.report.quality == nil)
    }

    @Test func resetDrainsPendingReference() async throws {
        let timeline = try PlayerTimeline(times: (0...8).map { CMTime(value: Int64($0), timescale: 30) })
        let pair = anchors
        let tracker = PlayerTracking { _, prior in
            if prior != nil { try await Task.sleep(for: .seconds(1)) }
            return [pair]
        }
        let frame = try image()
        for i in 0...8 { _ = try await tracker.process(frame, index: i, timeline: timeline) }
        await tracker.reset()
        let restart = try await tracker.process(frame, index: 0, timeline: timeline)
        #expect(restart.report.phase == .acquired)
        #expect(restart.report.referenceIndex == nil)
    }

    @Test func boundedStatistics() {
        var samples = RecentMeasurements()
        #expect(samples.distribution == "n/a")
        for i in 0..<8192 { samples.append(Double(i)) }
        #expect(samples.distribution == "6144.00/7987.00")
    }

    @Test func wideRecoveryNeedsStableUniquePair() throws {
        let camera = NormalizationCamera.estimate(width: 400, height: 200)
        var recovery = TrackRecovery()
        recovery.lost(at: 1)
        recovery.lost(at: 1.2)
        #expect(!recovery.requiresSearch(at: 1.24))
        #expect(recovery.requiresSearch(at: 1.25))
        let moved = anchors.mapPoints { $0 + ImagePoint(90, 0) }
        #expect(throws: TrackLoss.displaced) { try recovery.confirm([anchors], camera: camera) }
        #expect(throws: TrackLoss.ambiguous) { try recovery.confirm([anchors, moved], camera: camera) }
        #expect(throws: TrackLoss.displaced) { try recovery.confirm([anchors], camera: camera) }
        #expect(throws: TrackLoss.missing) { try recovery.confirm([], camera: camera) }
        #expect(throws: TrackLoss.displaced) { try recovery.confirm([anchors], camera: camera) }
        #expect(throws: TrackLoss.displaced) { try recovery.confirm([moved], camera: camera) }
        #expect(throws: TrackLoss.displaced) { try recovery.confirm([moved], camera: camera) }
        #expect(try recovery.confirm([moved], camera: camera).first == moved.first)
    }

    @Test func recoverOutsideLocalRegion() async throws {
        let timeline = try PlayerTimeline(times: (0...12).map { CMTime(value: Int64($0), timescale: 30) })
        let pair = anchors
        let tracker = PlayerTracking { _, prior in prior == nil ? [pair] : [] }
        let frame = try image()
        _ = try await tracker.process(frame, index: 0, timeline: timeline)
        _ = try await tracker.process(image(blank: true), index: 1, timeline: timeline)
        for i in 2...10 {
            let result = try await tracker.process(frame, index: i, timeline: timeline)
            #expect(result.report.phase == .lost && result.image == nil)
        }
        let recovered = try await tracker.process(frame, index: 11, timeline: timeline)
        #expect(recovered.report.phase == .reacquired)
        #expect(recovered.image != nil && recovered.report.quality == nil)
        let next = try await tracker.process(frame, index: 12, timeline: timeline)
        #expect(next.report.phase == .tracked)
    }
}
