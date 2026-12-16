import CoreGraphics
import Foundation
import Vision

/// A second, current landmark check is for offline diagnosis only.
final class PlayerReliability {
    let compare: Bool
    init(compare: Bool = true) { self.compare = compare }

    private let tracker = PlayerTracking()
    private var iris = PlayerIris()
    private var detector = FrameReliability()

    nonisolated(nonsending) func close() async { await tracker.reset() }

    nonisolated(nonsending) func inspect(_ input: PlayerFrame, timeline: PlayerTimeline) async throws -> PlayerFrame {
        var frame = input
        let index = frame.index
        let result = try await tracker.process(input.source, index: index, timeline: timeline)
        frame.tracking = result.report
        frame.output = result.image
        frame.alignment = result.alignment
        let gap = timeline.gaps.contains(index)
        if result.report.phase == .acquired || result.report.phase == .reacquired { iris = PlayerIris() }
        var observation: FrameReliability.Observation?
        if let crop = result.image, let plane = EyePlane(crop), let alignment = result.alignment,
            let points = result.report.crop, points.count == 2
        {
            let check = compare ? try await comparison(input, alignment: alignment, timeline: timeline) : nil
            frame.eyes = check?.eyes ?? []
            observation = .init(
                right: EyeSignal(plane, at: points[0]), left: EyeSignal(plane, at: points[1]),
                irises: check?.irises, faces: check?.faces, disagreement: check?.difference,
                coverage: alignment.coverage)
        }
        var report = detector.assess(result.report, observation: observation, gap: gap)
        if result.report.phase == .lost, let issue = Self.sceneIssue(frame.source) {
            report.faults.append(issue)
        }
        if report.verdict == .unreliable { iris = PlayerIris() }
        frame.reliability = report
        return frame
    }

    private struct Comparison {
        let eyes: [[CGPoint]]
        let faces: Int
        let difference: Double?
        let irises: IrisFrame
    }

    private nonisolated(nonsending) func comparison(
        _ frame: PlayerFrame, alignment: AlignmentReport, timeline: PlayerTimeline
    ) async throws -> Comparison {
        let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: frame.source)
        try Task.checkCancellation()
        let size = CGSize(width: frame.source.width, height: frame.source.height)
        var eyes = [[CGPoint]]()
        if faces.count == 1, let marks = faces.first?.landmarks {
            eyes = [marks.leftEye, marks.rightEye].compactMap {
                $0?.pointsInImageCoordinates(size, origin: .upperLeft)
            }
        }
        let reference = try? EyeAnchors(contours: eyes)
        let difference = reference.map { $0.offset(from: alignment.measured) / alignment.measured.span }
        let matched = (difference ?? 1) < 0.12
        let irises = iris.process(frame.source, eyes: matched ? eyes : [], index: frame.index, timeline: timeline)
        return Comparison(eyes: eyes, faces: faces.count, difference: difference, irises: irises)
    }

    /// A lost track has no eye pixels. Test only the scene and never infer eye visibility.
    static func sceneIssue(_ image: CGImage) -> ReliabilityReport.Issue? {
        guard
            let context = CGContext(
                data: nil, width: 32, height: 18, bitsPerComponent: 8,
                bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        guard let data = context.data else { return nil }
        let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 32 * 18)
        let mean = samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count)
        if mean < 16 { return .darkScene }
        if mean > 239 { return .brightScene }
        let spread = samples.reduce(0.0) { $0 + abs(Double($1) - mean) } / Double(samples.count)
        return spread < 3 ? .flatScene : nil
    }
}
