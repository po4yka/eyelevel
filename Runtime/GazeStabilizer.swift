import Foundation

/// Screen coordinates after calibration. Every time is a capture timestamp in seconds.
struct GazeStabilizer {
    enum Mode: String, CaseIterable, Codable, Sendable {
        case off, balanced, steady

        var title: String {
            switch self {
            case .off: "Off"
            case .balanced: "Balanced"
            case .steady: "Steady"
            }
        }
    }

    struct Eye: Codable, Sendable {
        let point: CGPoint
        let quality: Double

        var valid: Bool {
            point.x.isFinite && point.y.isFinite && (0...1).contains(quality)
        }
    }

    struct Frame: Codable, Sendable {
        let time: Double
        let reset: Bool
        let right, left: Eye?
    }

    struct Estimate: Codable, Sendable {
        let right, left: CGPoint?
    }

    private struct Track {
        var value: CGPoint?
        var pending = false
        var input: CGPoint?
        var velocity = SIMD2<Double>.zero

        func displacement(_ eye: Eye?, scale: SIMD2<Double>) -> SIMD2<Double>? {
            guard let eye, eye.valid, let value else { return nil }
            return Self.offset(eye.point, value, scale)
        }

        static func offset(_ point: CGPoint, _ origin: CGPoint, _ scale: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(point.x - origin.x, point.y - origin.y) * scale
        }

        mutating func update(_ eye: Eye?, motion: Motion) -> CGPoint? {
            guard let eye, eye.valid else {
                self = Track()
                return nil
            }
            guard let old = value, let step = displacement(eye, scale: motion.scale), motion.mode != .off else {
                self = Track(value: eye.point)
                return eye.point
            }
            let distance = hypot(step.x, step.y)
            // A large jump in one eye needs confirmation. Never substitute the other eye.
            if distance > 0.045 {
                if motion.agree || pending {
                    self = Track(value: eye.point)
                    return eye.point
                }
                pending = true
                velocity = .zero
                return old
            }
            pending = false
            let response = 1 - exp(-motion.dt * 24)
            let delta = Self.offset(eye.point, input ?? old, motion.scale)
            input = eye.point
            velocity += (delta / motion.dt - velocity) * response
            let speed = hypot(velocity.x, velocity.y)
            // Increase bandwidth during sustained motion. Attenuate weak fits at rest.
            let base = motion.mode == .steady ? 5.0 : 9.0
            let gain = motion.mode == .steady ? 42.0 : 65.0
            let rate = base * (0.55 + 0.45 * eye.quality) + gain * min(1.5, max(0, speed - 0.09))
            let weight = 1 - exp(-motion.dt * rate)
            let next = CGPoint(x: old.x + (eye.point.x - old.x) * weight, y: old.y + (eye.point.y - old.y) * weight)
            value = next
            return next
        }
    }

    private struct Motion {
        let dt: Double
        let scale: SIMD2<Double>
        let mode: Mode
        let agree: Bool
    }

    private let scale: SIMD2<Double>
    private let mode: Mode
    private var previous: Double?
    private var right = Track()
    private var left = Track()

    init(width: Int, height: Int, mode: Mode) {
        let diagonal = hypot(Double(width), Double(height))
        scale = SIMD2(Double(width), Double(height)) / diagonal
        self.mode = mode
    }

    mutating func update(_ frame: Frame) -> Estimate {
        let dt = frame.time - (previous ?? frame.time)
        if frame.reset || !dt.isFinite || dt <= 0 || dt > 0.1 {
            right = Track()
            left = Track()
        }
        guard frame.time.isFinite else {
            previous = nil
            return Estimate(right: nil, left: nil)
        }
        previous = frame.time
        let motion = Motion(dt: dt, scale: scale, mode: mode, agree: agrees(frame))
        return Estimate(right: right.update(frame.right, motion: motion), left: left.update(frame.left, motion: motion))
    }

    private func agrees(_ frame: Frame) -> Bool {
        guard let a = right.displacement(frame.right, scale: scale),
            let b = left.displacement(frame.left, scale: scale)
        else { return false }
        let magnitude = max(hypot(a.x, a.y), hypot(b.x, b.y))
        return hypot(a.x - b.x, a.y - b.y) < magnitude * 0.55
    }
}
