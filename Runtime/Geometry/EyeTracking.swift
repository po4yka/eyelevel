import Foundation
import simd

extension EyeAnchors {
    /// Select the ends of the lid contours along the interocular axis. Never use pupils.
    init(contours: [[CGPoint]]) throws {
        guard contours.count == 2, contours.allSatisfy({ $0.count >= 4 }) else { throw GeometryFailure.missing }
        let points = contours.map { $0.map { ImagePoint($0.x, $0.y) } }
        let centers = points.map { $0.reduce(.zero, +) / Double($0.count) }
        let distance = simd_distance(centers[0], centers[1])
        guard distance.isFinite, distance >= 12 else { throw GeometryFailure.landmarks }
        let axis = (centers[1] - centers[0]) / distance
        let anchors = try points.map { eye in
            let ordered = eye.sorted { simd_dot($0, axis) < simd_dot($1, axis) }
            guard let first = ordered.first, let last = ordered.last,
                (0.12...0.85).contains(simd_distance(first, last) / distance)
            else { throw GeometryFailure.landmarks }
            return (first + last) / 2
        }
        self =
            anchors[0].x < anchors[1].x
            ? EyeAnchors(first: anchors[0], second: anchors[1])
            : EyeAnchors(first: anchors[1], second: anchors[0])
    }

    var roll: Double { atan2(second.y - first.y, second.x - first.x) * 180 / .pi }

    func offset(from other: EyeAnchors) -> Double {
        max(simd_distance(first, other.first), simd_distance(second, other.second))
    }
}

/// A causal filter for the offline detector. Increase the cutoff during motion.
struct EyeTracking {
    private struct Sample {
        let index: Int
        let time: Double
        let anchors: EyeAnchors
    }

    private var previous: Sample?

    mutating func update(_ input: EyeAnchors, index: Int, time: Double, reset: Bool) -> EyeAnchors {
        var result = input
        defer { previous = Sample(index: index, time: time, anchors: result) }
        guard !reset, let last = previous, index == last.index + 1 else { return result }
        let dt = time - last.time
        let displacement = input.offset(from: last.anchors) / last.anchors.span
        guard dt > 0, dt <= 0.1, displacement < 0.25 else { return result }
        let cutoff = 3 + 8 * displacement / dt
        let weight = 1 - exp(-2 * Double.pi * cutoff * dt)
        result = EyeAnchors(
            first: last.anchors.first + weight * (input.first - last.anchors.first),
            second: last.anchors.second + weight * (input.second - last.anchors.second))
        return result
    }
}
