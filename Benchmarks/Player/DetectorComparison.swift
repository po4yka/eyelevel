import Foundation
import Vision
import simd

enum DetectorPair: String, CaseIterable, Sendable {
    case iris = "Pupil / iris"
    case anchors = "Eye anchors"

    var first: String { self == .iris ? "Vision pupil" : "Vision anchor" }
    var second: String { self == .iris ? "Eyelevel iris" : "Tracked anchor" }
}

struct DetectorEye: Sendable {
    var anchor: CGPoint?
    var pupil: CGPoint?
    var tracked: CGPoint?
    var iris: CGPoint?
    var region: CGRect?
    var state = IrisReading.State.missing
    var quality: Double?

    func positions(_ pair: DetectorPair) -> (CGPoint?, CGPoint?) {
        pair == .iris ? (pupil, iris) : (anchor, tracked)
    }

    func distance(_ pair: DetectorPair) -> Double? {
        let (a, b) = positions(pair)
        guard let a, let b else { return nil }
        return hypot(a.x - b.x, a.y - b.y)
    }

    static func pupil(_ candidates: [CGPoint], near point: ImagePoint, span: Double) -> CGPoint? {
        let matches = candidates.filter { simd_distance(ImagePoint($0.x, $0.y), point) < span / 2 }
        return matches.count == 1 ? matches.first : nil
    }
}

struct DetectorSample: Sendable {
    let index: Int
    let right: DetectorEye
    let left: DetectorEye
    let phase: TrackingReport.Phase
    var reason: TrackLoss?
    var blink: BlinkPhase?
    var faces = 0
    var visionMS = 0.0
    var irisMS = 0.0
    var trackMS = 0.0

    var initialized: Bool { phase == .acquired || phase == .reacquired }
}

struct DetectorLandmarks {
    var faceBox: CGRect?
    var faces = 0
    var eyes = [[CGPoint]]()
    var pupils = [CGPoint]()
    var head: [Double]?

    /// Nose displacement in the eye basis, image translation, relative scale and roll.
    static func geometry(eyes: [[CGPoint]], nose: [CGPoint], size: CGSize) -> [Double]? {
        guard let anchors = try? EyeAnchors(contours: eyes), nose.count >= 3,
            size.width > 0, size.height > 0, anchors.span >= 12,
            (nose + eyes.flatMap { $0 }).allSatisfy({
                (0..<size.width).contains($0.x) && (0..<size.height).contains($0.y)
            })
        else { return nil }
        let center = (anchors.first + anchors.second) / 2
        let axis = (anchors.second - anchors.first) / anchors.span
        let base = nose.reduce(ImagePoint.zero) { $0 + ImagePoint($1.x, $1.y) } / Double(nose.count)
        let offset = (base - center) / anchors.span
        let horizontal = simd_dot(offset, axis)
        let vertical = simd_dot(offset, ImagePoint(-axis.y, axis.x))
        guard abs(horizontal) < 1, (0...1.5).contains(vertical), axis.x > 0.4 else { return nil }
        return [
            horizontal, vertical, center.x / size.width, center.y / size.height,
            log(anchors.span / size.width), atan2(axis.y, axis.x),
        ]
    }

    static func detect(_ image: CGImage) async throws -> Self {
        let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
        var result = Self(faces: faces.count)
        guard faces.count == 1, let marks = faces.first?.landmarks else { return result }
        let size = CGSize(width: image.width, height: image.height)
        result.faceBox = faces.first?.boundingBox.toImageCoordinates(size, origin: .upperLeft)
        result.eyes = [marks.leftEye, marks.rightEye].map {
            $0.pointsInImageCoordinates(size, origin: .upperLeft)
        }
        result.head = geometry(
            eyes: result.eyes,
            nose: marks.nose.pointsInImageCoordinates(size, origin: .upperLeft), size: size)
        result.pupils = [marks.leftPupil, marks.rightPupil].compactMap {
            let points = $0.pointsInImageCoordinates(size, origin: .upperLeft)
            guard points.count == 1 else {
                return nil
            }
            return points.first
        }
        return result
    }

    func sample(index: Int, iris: IrisFrame, report: TrackingReport) -> DetectorSample {
        let anchors = try? EyeAnchors(contours: eyes)
        func eye(_ mark: IrisMark, at side: Int) -> DetectorEye {
            var value = DetectorEye(
                iris: mark.center, region: mark.region, state: mark.reading.state, quality: mark.reading.fit?.quality)
            if let anchors {
                let point = anchors.points[side]
                value.anchor = CGPoint(x: point.x, y: point.y)
                value.pupil = DetectorEye.pupil(pupils, near: point, span: anchors.span)
            }
            if let measured = report.measured, measured.count == 2 {
                let point = measured[side]
                value.tracked = CGPoint(x: point.x, y: point.y)
            }
            return value
        }
        return DetectorSample(
            index: index, right: eye(iris.right, at: 0), left: eye(iris.left, at: 1), phase: report.phase,
            reason: report.reason, blink: iris.phase, faces: faces)
    }
}
