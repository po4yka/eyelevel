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
    var faces = 0
    var eyes = [[CGPoint]]()
    var pupils = [CGPoint]()

    static func detect(_ image: CGImage) async throws -> Self {
        let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
        var result = Self(faces: faces.count)
        guard faces.count == 1, let marks = faces.first?.landmarks else { return result }
        let size = CGSize(width: image.width, height: image.height)
        result.eyes = [marks.leftEye, marks.rightEye].map {
            $0.pointsInImageCoordinates(size, origin: .upperLeft)
        }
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
