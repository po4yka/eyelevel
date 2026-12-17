import CoreMedia
import Foundation
import Testing

struct ReliabilityTests {
    private let point = ImagePoint(68, 64)
    private let tracked = TrackingReport(phase: .tracked, vision: false, quality: 0.92, support: 15, offset: 1)

    private func signal(_ base: Int = 100, amplitude: Int = 22) throws -> EyeSignal {
        let pixels = (0..<32768).map { Int16(base + ($0 % 2 == 0 ? amplitude : -amplitude)) }
        let plane = try #require(EyePlane(pixels: pixels))
        return try #require(EyeSignal(plane, at: point))
    }

    private func observation(_ signal: EyeSignal?, phase: BlinkPhase = .open, faces: Int = 1, error: Double? = 0.02)
        throws -> FrameReliability.Observation
    {
        let fit = IrisFit(x: 47, y: 31, radius: 13, quality: 0.8)
        let reading = phase == .closed ? IrisReading(state: .blink) : IrisReading(state: .visible, raw: fit, fit: fit)
        let mark = IrisMark(reading, geometry: nil, warp: nil)
        return .init(
            right: signal, left: try self.signal(), irises: IrisFrame(right: mark, left: mark, phase: phase),
            faces: faces, disagreement: error, coverage: 1)
    }

    @Test func clippedExposureAndMissingPixels() throws {
        let plane = try #require(EyePlane(pixels: Array(repeating: -1, count: 32768)))
        #expect(EyeSignal(plane, at: point) == nil)
        #expect(EyeSignal(plane, at: .zero) == nil)
        var detector = FrameReliability()
        for (value, issue) in [(0, EyeReliability.Issue.dark), (255, .bright), (105, .flat)] {
            let input = try observation(signal(value, amplitude: 0))
            let report = detector.assess(tracked, observation: input, gap: false)
            #expect(report.verdict == .unreliable)
            #expect(report.right?.faults.contains(issue) == true)
            #expect(report.left?.irisValid == true)
        }
        let outside = detector.assess(tracked, observation: try observation(nil), gap: false)
        #expect(outside.right?.faults == [.outside])
        #expect(outside.verdict == .unreliable)
    }

    @Test func blurAndExposureStep() throws {
        let pixels = (0..<32768).map { Int16($0 % 256) }
        let plane = try #require(EyePlane(pixels: pixels))
        let smooth = try #require(EyeSignal(plane, at: point))
        var detector = FrameReliability()
        let report = detector.assess(tracked, observation: try observation(smooth), gap: false)
        #expect(report.verdict == .review)
        #expect(report.right?.warnings == [.blur])
        let change = detector.assess(tracked, observation: try observation(signal(170)), gap: false)
        #expect(change.right?.warnings == [.exposureChange])
        let gap = detector.assess(tracked, observation: try observation(signal()), gap: true)
        #expect(gap.warnings == [.gap])
    }

    @Test func closedLidsPreserveFrame() throws {
        var detector = FrameReliability()
        let input = try observation(signal(), phase: .closed)
        let report = detector.assess(tracked, observation: input, gap: false)
        #expect(report.verdict == .reliable)
        #expect(report.right?.irisValid == false)
        #expect(report.left?.irisValid == false)
        let weak = EyeReliability(signal: try signal(), reading: IrisReading(state: .weak), previous: nil)
        #expect(weak.warnings == [.weakIris])
        #expect(!weak.irisValid)
    }

    @Test func rejectConflictsAndWaitForRecovery() throws {
        var detector = FrameReliability()
        let good = try observation(signal())
        let ambiguous = try observation(signal(), faces: 2, error: nil)
        #expect(detector.assess(tracked, observation: ambiguous, gap: false).faults == [.multipleFaces])
        let wrong = try observation(signal(), error: 0.12)
        #expect(detector.assess(tracked, observation: wrong, gap: false).faults == [.disagreement])
        #expect(detector.assess(tracked, observation: good, gap: false).warnings == [.recovery])
        let shaky = TrackingReport(phase: .keyframe, vision: false, quality: 0.3, support: 6, offset: 8)
        let report = detector.assess(shaky, observation: good, gap: false)
        #expect(report.warnings == [.keyframe, .weakFlow, .offset])
        #expect(detector.assess(tracked, observation: good, gap: false).verdict == .review)
        #expect(detector.assess(tracked, observation: good, gap: false).verdict == .reliable)
        let loss = TrackingReport(phase: .lost, vision: true, reason: .missing)
        let lost = detector.assess(loss, observation: good, gap: false)
        #expect(lost.verdict == .unreliable && lost.right == nil && lost.left == nil)
        #expect(detector.assess(tracked, observation: nil, gap: false).faults == [.invalidCrop])
    }

    @Test func inspectBlankSource() async throws {
        let timeline = try PlayerTimeline(times: [.zero])
        for (level, expected) in [(0, ReliabilityReport.Issue.darkScene), (120, .flatScene), (255, .brightScene)] {
            let pixels = Data(repeating: UInt8(level), count: 256 * 128)
            let provider = try #require(CGDataProvider(data: pixels as CFData))
            let image = try #require(
                CGImage(
                    width: 256, height: 128, bitsPerComponent: 8, bitsPerPixel: 8,
                    bytesPerRow: 256, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let input = PlayerFrame(index: 0, source: image, decodeMS: 0)
            let result = try await PlayerReliability().inspect(input, timeline: timeline)
            #expect(result.reliability?.faults == [.trackingLoss, expected])
            #expect(result.reliability?.verdict == .unreliable)
            #expect(result.output == nil)
        }
    }

    @Test func geometryOnly() throws {
        var detector = FrameReliability()
        let input = FrameReliability.Observation(
            right: try signal(), left: try signal(), irises: nil, faces: nil, disagreement: nil, coverage: 1)
        let report = detector.assess(tracked, observation: input, gap: false)
        #expect(report.verdict == .reliable)
        #expect(report.faces == nil && report.right?.iris == nil)
        #expect(report.left?.irisValid == false)
        let dark = FrameReliability.Observation(
            right: try signal(0, amplitude: 0), left: try signal(), irises: nil, faces: nil, disagreement: nil,
            coverage: 1)
        #expect(detector.assess(tracked, observation: dark, gap: false).verdict == .unreliable)
    }

    @Test func clippedIrisNeedsReview() throws {
        let clear = IrisFit(x: 32.5, y: 28, radius: 14, quality: 0.8)
        let clipped = IrisFit(x: 63, y: 28, radius: 14, quality: 0.8)
        for (raw, fit) in [(clear, clear), (clear, clipped), (clipped, clear)] {
            let reading = IrisReading(state: .visible, raw: raw, fit: fit)
            let eye = EyeReliability(signal: try signal(), reading: reading, previous: nil)
            let valid = raw.x == clear.x && fit.x == clear.x
            #expect(eye.irisValid == valid)
            #expect(eye.warnings == (valid ? [] : [.clippedIris]))
        }
    }

    @Test func sourceScaleConflict() {
        let fit = IrisFit(x: 47, y: 28, radius: 14, quality: 0.8)
        func mark(_ width: Double, _ radius: Double) -> IrisMark {
            var result = IrisMark(IrisReading(state: .visible, raw: fit, fit: fit), geometry: nil, warp: nil)
            result.region = CGRect(x: 0, y: 0, width: width, height: 64)
            result.radius = radius
            return result
        }
        let left = mark(96, 14)
        #expect(IrisFrame(right: mark(116, 17), left: left, phase: .open).conflictingFits)
        #expect(!IrisFrame(right: mark(99, 17), left: left, phase: .open).conflictingFits)
        #expect(!IrisFrame(right: mark(116, 15), left: left, phase: .open).conflictingFits)
    }

    @Test func firstFrameAfterReopening() throws {
        var detector = FrameReliability()
        let opening = try observation(signal(), phase: .reopening)
        let open = try observation(signal())
        _ = detector.assess(tracked, observation: opening, gap: false)
        let first = detector.assess(tracked, observation: open, gap: false)
        #expect(first.right?.warnings == [.settlingIris] && first.left?.irisValid == false)
        #expect(first.verdict == .review)
        #expect(detector.assess(tracked, observation: open, gap: false).verdict == .reliable)
        _ = detector.assess(tracked, observation: opening, gap: false)
        #expect(detector.assess(tracked, observation: open, gap: true).right?.irisValid == true)
    }

    @Test func conflictingIrisesNeedReview() throws {
        func mark(_ x: Double, _ y: Double, _ radius: Double) -> IrisMark {
            let fit = IrisFit(x: x, y: y, radius: radius, quality: 0.9)
            return IrisMark(IrisReading(state: .visible, raw: fit, fit: fit), geometry: nil, warp: nil)
        }
        let left = mark(47, 30, 14)
        for right in [mark(62, 30, 14), mark(47, 38, 14), mark(47, 30, 9)] {
            var detector = FrameReliability()
            let pair = IrisFrame(right: right, left: left, phase: .open)
            let input = FrameReliability.Observation(
                right: try signal(), left: try signal(), irises: pair,
                faces: 1, disagreement: 0.01, coverage: 1)
            let result = detector.assess(tracked, observation: input, gap: false)
            #expect(result.verdict == .review && result.warnings == [.eyeUncertain])
            #expect(result.left?.irisValid == false && result.right?.irisValid == false)
            #expect(result.right?.warnings == [.irisConflict])
        }
        #expect(IrisFrame(right: left, left: left, phase: .reopening).conflictingFits)
        #expect(!IrisFrame(right: mark(42, 31, 13), left: left, phase: .open).conflictingFits)
    }
}
