import Foundation
import simd

/// Pixel edges have integer coordinates. The center of the first pixel is (0.5, 0.5).
typealias ImagePoint = SIMD2<Double>

struct NormalizationCamera: Codable, Sendable {
    let width: Int
    let height: Int
    let fx: Double
    let fy: Double
    let cx: Double
    let cy: Double
    let k1: Double
    let k2: Double
    let k3: Double
    let p1: Double
    let p2: Double

    static func estimate(width: Int, height: Int) -> Self {
        let focal = Double(max(width, height))
        return Self(
            width: width, height: height, fx: focal, fy: focal, cx: Double(width) / 2,
            cy: Double(height) / 2, k1: 0, k2: 0, k3: 0, p1: 0, p2: 0)
    }

    func validate(width: Int, height: Int) throws {
        guard self.width == width, self.height == height, width > 0, height > 0,
            (0...Double(width)).contains(cx), (0...Double(height)).contains(cy),
            fx > 0, fy > 0, [fx, fy, k1, k2, k3, p1, p2].allSatisfy(\.isFinite)
        else { throw GeometryFailure.camera }
    }

    var center: ImagePoint { ImagePoint(cx, cy) }
    var focal: ImagePoint { ImagePoint(fx, fy) }

    /// Brown-Conrady distortion in physical camera coordinates.
    func distort(_ p: ImagePoint) -> ImagePoint {
        let r2 = simd_length_squared(p)
        let radial = 1 + r2 * (k1 + r2 * (k2 + r2 * k3))
        let tangent = ImagePoint(p2, p1)
        return p * (radial + 2 * simd_dot(p, tangent)) + tangent * r2
    }

    func ray(_ pixel: ImagePoint) throws -> SIMD3<Double> {
        let goal = (pixel - center) / focal
        var xy = goal
        for _ in 0..<16 {
            let residual = goal - distort(xy)
            if simd_length(residual * focal) < 1e-7 { return simd_normalize(SIMD3(xy, 1)) }
            let h = 1e-6
            let x = (distort(xy + ImagePoint(h, 0)) - distort(xy)) / h
            let y = (distort(xy + ImagePoint(0, h)) - distort(xy)) / h
            let jacobian = simd_double2x2(columns: (x, y))
            guard jacobian.determinant > 1e-8 else { throw GeometryFailure.distortion }
            xy += jacobian.inverse * residual
        }
        throw GeometryFailure.distortion
    }
}

enum GeometryFailure: String, LocalizedError {
    case camera = "Invalid camera parameters or image size."
    case missing = "Need one face with both eye contours."
    case landmarks = "Unreliable eye geometry."
    case distortion = "Invalid lens projection."
    case outside = "Eye region outside the frame."

    var errorDescription: String? { rawValue }
}

enum NormalizedRegion {
    case eyes
    case face

    var width: Int { 256 }
    var height: Int { self == .eyes ? 128 : 256 }
    var center: ImagePoint { ImagePoint(128, self == .eyes ? 64 : 96) }
    var separation: Double { self == .eyes ? 120 : 88 }
}

struct EyeAnchors: Sendable {
    let first: ImagePoint
    let second: ImagePoint

    var span: Double { simd_distance(first, second) }

    func validate(_ camera: NormalizationCamera) throws {
        for point in [first, second] {
            guard point.x >= 0, point.y >= 0, point.x < Double(camera.width), point.y < Double(camera.height)
            else { throw GeometryFailure.outside }
        }
        guard span >= 12, second.x - first.x > 0.4 * span else { throw GeometryFailure.landmarks }
    }
}

/// The two corner midpoints approximate eye centers at equal radial distance.
struct Normalization: Sendable {
    let camera: NormalizationCamera
    let region: NormalizedRegion
    let rotation: simd_double3x3
    let focal: Double

    init(camera: NormalizationCamera, anchors: EyeAnchors, region: NormalizedRegion) throws {
        try camera.validate(width: camera.width, height: camera.height)
        try anchors.validate(camera)
        let a = try camera.ray(anchors.first)
        let b = try camera.ray(anchors.second)
        let forward = simd_normalize(a + b)
        let right = simd_normalize(b - a)
        let down = simd_normalize(simd_cross(forward, right))
        let f = region.separation * simd_dot(forward, a) / simd_length(b - a)
        guard f.isFinite, f > 0, down.y > 0 else { throw GeometryFailure.landmarks }
        self.camera = camera
        self.region = region
        rotation = simd_double3x3(rows: [right, down, forward])
        focal = f
    }

    func project(_ pixel: ImagePoint) throws -> ImagePoint {
        let v = try rotation * camera.ray(pixel)
        guard v.z > 1e-8 else { throw GeometryFailure.distortion }
        return region.center + ImagePoint(v.x, v.y) * (focal / v.z)
    }

    func source(_ pixel: ImagePoint) throws -> ImagePoint {
        let v = rotation.transpose * SIMD3((pixel - region.center) / focal, 1)
        guard v.z > 1e-8 else { throw GeometryFailure.distortion }
        let result = camera.center + camera.focal * camera.distort(ImagePoint(v.x, v.y) / v.z)
        guard result.x.isFinite, result.y.isFinite else { throw GeometryFailure.distortion }
        return result
    }

    /// Rotate directions without distance scaling or translation.
    func direction(_ vector: SIMD3<Double>) throws -> SIMD3<Double> {
        let length = simd_length(vector)
        guard length.isFinite, length > 0 else { throw GeometryFailure.landmarks }
        return rotation * (vector / length)
    }

    func outline() throws -> [CGPoint] {
        let w = Double(region.width)
        let h = Double(region.height)
        let corners = [ImagePoint.zero, ImagePoint(w, 0), ImagePoint(w, h), ImagePoint(0, h)]
        var path = [CGPoint]()
        for (i, start) in corners.enumerated() {
            let end = corners[(i + 1) % corners.count]
            for j in 0..<12 {
                let p = try source(start + (end - start) * (Double(j) / 12))
                path.append(CGPoint(x: p.x, y: p.y))
            }
        }
        return path
    }
}
