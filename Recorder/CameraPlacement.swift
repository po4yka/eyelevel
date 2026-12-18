import Foundation

/// Display center is the origin. Right and up are positive as seen by the operator.
/// Positive Z points out of the display. Angles describe the optical axis, not the head.
struct CameraPlacement: Codable, Equatable, Sendable {
    enum Source: String, Codable { case planned, measured }
    let source: Source
    let x, y, z, yaw, pitch, roll: Double

    var components: [Double] { [x, y, z, yaw, pitch, roll] }

    var valid: Bool {
        components.prefix(3).allSatisfy { abs($0) <= 5000 }
            && abs(yaw) < 90 && abs(pitch) < 90 && abs(roll) <= 180
    }

    var argument: String {
        ([source.rawValue] + components.map { String($0) }).joined(separator: ",")
    }

    init?(source: Source, values: [Double]) {
        guard values.count == 6 else { return nil }
        self.source = source
        (x, y, z) = (values[0], values[1], values[2])
        (yaw, pitch, roll) = (values[3], values[4], values[5])
        guard valid else { return nil }
    }

    init?(argument: String) {
        let fields = argument.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 7, let source = Source(rawValue: String(fields[0])) else { return nil }
        self.init(source: source, values: fields.dropFirst().compactMap { Double($0) })
    }

    func valid(for label: String?) -> Bool {
        guard let label else { return false }
        return valid && !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && label.utf8.count <= 128 && !label.hasPrefix("--")
    }

    var centered: Bool { x == 0 && y == 0 && yaw == 0 && pitch == 0 && roll == 0 }

    /// The implied optical-center distance assumes that the eyes are on the screen normal.
    func rangeMM(eyeDistance: Double) -> Double? {
        guard eyeDistance.isFinite, eyeDistance > max(0, z) else { return nil }
        return hypot(hypot(x, y), eyeDistance - z)
    }

    enum Preset: String, CaseIterable {
        case upperLeft = "upper-left"
        case above
        case upperRight = "upper-right"
        case left, front, right
        case lowerLeft = "lower-left"
        case below
        case lowerRight = "lower-right"
        case farLeft = "far-left"
        case farRight = "far-right"

        var angles: (Double, Double) {
            switch self {
            case .upperLeft: (-15, 15)
            case .above: (0, 15)
            case .upperRight: (15, 15)
            case .left: (-15, 0)
            case .front: (0, 0)
            case .right: (15, 0)
            case .lowerLeft: (-15, -15)
            case .below: (0, -15)
            case .lowerRight: (15, -15)
            case .farLeft: (-30, 0)
            case .farRight: (30, 0)
            }
        }

        func placement(at distance: Double) -> CameraPlacement? {
            guard distance.isFinite, distance > 0 else { return nil }
            let (horizontal, vertical) = angles
            let x = distance * tan(horizontal * .pi / 180)
            let y = hypot(distance, x) * tan(vertical * .pi / 180)
            return CameraPlacement(
                source: .planned,
                values: [
                    x.rounded(), y.rounded(), 0, horizontal == 0 ? 0 : -horizontal, vertical == 0 ? 0 : -vertical, 0,
                ])
        }
    }
}
