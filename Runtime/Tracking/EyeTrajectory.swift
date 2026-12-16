import Foundation
import simd

enum TrackLoss: String, Error, Encodable {
    case missing, ambiguous, displaced, drift, weak, outside, offset
}

struct TrackingReport: Encodable, Sendable {
    enum Phase: String, Encodable {
        case acquired, tracked, keyframe, corrected, reacquired, lost
    }

    let phase: Phase
    let vision: Bool
    var reason: TrackLoss?
    var predicted: [ImagePoint]?
    var measured: [ImagePoint]?
    var crop: [ImagePoint]?
    var quality: Double?
    var support: Int?
    var offset: Double?
    var referenceIndex: Int?
    var drift: Double?
}

extension EyeAnchors {
    var points: [ImagePoint] { [first, second] }
    var midpoint: ImagePoint { (first + second) / 2 }

    func mapPoints(_ transform: (ImagePoint) throws -> ImagePoint) rethrows -> Self {
        try Self(first: transform(first), second: transform(second))
    }

    func add(_ other: Self, scale: Double) -> Self {
        Self(first: first + other.first * scale, second: second + other.second * scale)
    }
}

struct EyeTrajectory {
    private struct Pose {
        let index: Int
        let time: Double
        let anchors: EyeAnchors
    }

    private var history = [Pose]()
    private var velocity = EyeAnchors(first: .zero, second: .zero)
    private(set) var lastKnown: EyeAnchors?

    mutating func lose() {
        history.removeAll(keepingCapacity: true)
        velocity = EyeAnchors(first: .zero, second: .zero)
    }

    func prediction(at time: Double) -> EyeAnchors? {
        guard let last = history.last else { return nil }
        let delta = time - last.time
        guard delta > 0, delta <= 0.1 else { return nil }
        let speed = max(simd_length(velocity.first), simd_length(velocity.second))
        return last.anchors.add(velocity, scale: min(delta, 0.1 * last.anchors.span / max(speed, 0.001)))
    }

    mutating func accept(_ pair: EyeAnchors, index: Int, time: Double) {
        if let last = history.last, time > last.time {
            let instant = pair.add(last.anchors, scale: -1)
            let weight = 1 - exp(-32 * (time - last.time))
            velocity = instant.mapPoints { $0 * (weight / (time - last.time)) }.add(velocity, scale: 1 - weight)
        }
        history.append(Pose(index: index, time: time, anchors: pair))
        if history.count > 8 { history.removeFirst() }
        // An isolated reacquisition must not move the search area after another loss.
        if lastKnown == nil || history.count >= 3 { lastKnown = pair }
    }

    static func select(_ faces: [EyeAnchors], near prior: EyeAnchors?, camera: NormalizationCamera) throws -> EyeAnchors
    {
        guard !faces.isEmpty else { throw TrackLoss.missing }
        if let prior {
            let nearby = faces.filter {
                (0.7...1.4).contains($0.span / prior.span) && $0.offset(from: prior) < prior.span * 0.55
            }
            guard nearby.count <= 1 else { throw TrackLoss.ambiguous }
            guard let match = nearby.first else { throw TrackLoss.displaced }
            return match
        }
        let central = faces.filter {
            let distance = simd_abs($0.midpoint - camera.center)
            return distance.x <= Double(camera.width) * 0.38 && distance.y <= Double(camera.height) * 0.38
        }
        guard let largest = central.max(by: { $0.span < $1.span }) else { throw TrackLoss.displaced }
        return largest
    }

    /// Compare to the pose of the reference frame. Never move the track back to that frame.
    func correction(_ faces: [EyeAnchors], index: Int, camera: NormalizationCamera) throws -> (EyeAnchors, Double)? {
        guard let pose = history.first(where: { $0.index == index }) else { return nil }
        let old = pose.anchors
        let match = try Self.select(faces, near: old, camera: camera)
        let error = match.offset(from: old) / old.span
        guard error < 0.12 else { throw TrackLoss.drift }
        let gain = min(0.65, 0.025 / max(error, 0.0001))
        return (match.add(old, scale: -1).mapPoints { $0 * gain }, error)
    }
}

/// A stale position cannot restrict the search indefinitely. Confirm a unique
/// central pair in three successive frames before starting a new segment.
struct TrackRecovery {
    private var since: Double?
    private var candidate: EyeAnchors?
    private var count = 0

    mutating func lost(at time: Double?) {
        if since == nil { since = time }
    }

    func requiresSearch(at time: Double) -> Bool {
        guard let since else { return false }
        return time - since >= 0.25
    }

    mutating func confirm(_ faces: [EyeAnchors], camera: NormalizationCamera) throws -> EyeAnchors {
        guard faces.count == 1, let pair = try? EyeTrajectory.select(faces, near: nil, camera: camera) else {
            candidate = nil
            count = 0
            if faces.isEmpty { throw TrackLoss.missing }
            throw faces.count > 1 ? TrackLoss.ambiguous : TrackLoss.displaced
        }
        if let candidate, pair.offset(from: candidate) <= 0.15 * candidate.span {
            count += 1
        } else {
            candidate = pair
            count = 1
        }
        guard count >= 3 else { throw TrackLoss.displaced }
        candidate = nil
        count = 0
        return pair
    }
}
