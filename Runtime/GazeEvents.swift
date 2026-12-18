import Foundation

/// Coordinates are display pixels. Times refer to the source frames, not confirmation time.
struct GazeEvent: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case fixation, saccade
    }

    let kind: Kind
    let start, end: Double
    let first, last: Int
    let origin, destination, center: CGPoint
    let spread, peak: Double

    var duration: Double { end - start }
    var amplitude: Double { hypot(destination.x - origin.x, destination.y - origin.y) }

    var valid: Bool {
        first >= 0 && last > first && start >= 0 && duration > 0 && duration.isFinite
            && peak.isFinite && peak >= 0 && spread.isFinite && spread >= 0
            && [origin, destination, center].allSatisfy { $0.x.isFinite && $0.y.isFinite }
            && amplitude.isFinite
    }
}

/// One bounded causal detector per session. No target labels or future samples.
struct GazeEventDetector {
    enum Phase: String, Codable, Sendable {
        case unavailable, acquiring, moving, fixation, saccade
    }

    struct Reading: Encodable, Sendable {
        let phase: Phase
        var event: GazeEvent?
    }

    private struct Sample {
        let time: Double
        let index: Int
        let right, left: CGPoint
        var point: CGPoint { CGPoint(x: right.x / 2 + left.x / 2, y: right.y / 2 + left.y / 2) }

        var separation: CGPoint { CGPoint(x: right.x - left.x, y: right.y - left.y) }

        func distance(from other: Self) -> Double {
            hypot(point.x - other.point.x, point.y - other.point.y)
        }

        func divergence(from other: Self) -> Double {
            let x = (right.x - other.right.x) - (left.x - other.left.x)
            let y = (right.y - other.right.y) - (left.y - other.left.y)
            return hypot(x, y)
        }

        func coherent(with other: Self) -> Bool {
            divergence(from: other) <= distance(from: other) * 0.8
        }
    }

    private struct Bounds {
        var low, high: CGPoint
        var spread: Double { hypot(high.x - low.x, high.y - low.y) }

        init(_ point: CGPoint) {
            low = point
            high = point
        }

        mutating func include(_ point: CGPoint) {
            low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
            high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
        }
    }

    private struct Segment {
        let start: Sample
        var last: Sample
        var center: CGPoint
        var midpoints, right, left, separation: Bounds
        var count = 1
        var peak = 0.0
        var spread: Double { midpoints.spread }

        init(_ sample: Sample) {
            start = sample
            last = sample
            center = sample.point
            midpoints = Bounds(center)
            right = Bounds(sample.right)
            left = Bounds(sample.left)
            separation = Bounds(sample.separation)
        }

        mutating func add(_ sample: Sample, speed: Double) {
            count += 1
            let point = sample.point
            center.x += (point.x - center.x) / Double(count)
            center.y += (point.y - center.y) / Double(count)
            midpoints.include(point)
            right.include(sample.right)
            left.include(sample.left)
            separation.include(sample.separation)
            last = sample
            peak = max(peak, speed)
        }

        func event(_ kind: GazeEvent.Kind) -> GazeEvent {
            GazeEvent(
                kind: kind, start: start.time, end: last.time, first: start.index, last: last.index,
                origin: start.point, destination: last.point, center: center, spread: spread, peak: peak)
        }
    }

    private let size: CGSize
    private let diagonal: Double
    private var previous: Sample?
    private var dwell: Segment?
    private var flight: Segment?
    private var blocked = false

    init(width: Int, height: Int) {
        size = CGSize(width: width, height: height)
        diagonal = hypot(Double(width), Double(height))
    }

    mutating func update(_ frame: GazeStabilizer.Frame, index: Int) -> Reading {
        guard frame.time.isFinite, let right = frame.right, let left = frame.left, right.valid, left.valid,
            let a = pixels(right.point), let b = pixels(left.point)
        else {
            previous = nil
            dwell = nil
            flight = nil
            blocked = false
            return Reading(phase: .unavailable)
        }
        let current = Sample(time: frame.time, index: index, right: a, left: b)
        defer { previous = current }
        guard !frame.reset, let prior = previous, index > prior.index,
            frame.time > prior.time, frame.time - prior.time <= 0.1
        else {
            dwell = Segment(current)
            flight = nil
            blocked = false
            return Reading(phase: .acquiring)
        }
        let speed = current.distance(from: prior) / (current.time - prior.time)
        if flight != nil {
            return advance(current, prior: prior, speed: speed)
        }
        if speed <= diagonal * 0.6 { blocked = false }
        if speed >= diagonal * 1.2 && current.distance(from: prior) >= diagonal * 0.016 {
            dwell = nil
            if !blocked && current.coherent(with: prior) {
                flight = Segment(prior)
                flight?.add(current, speed: speed)
            } else {
                blocked = true
            }
            return Reading(phase: .moving)
        }
        return settle(current, speed: speed)
    }

    private func pixels(_ point: CGPoint) -> CGPoint? {
        let result = CGPoint(x: point.x * size.width, y: point.y * size.height)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }

    private mutating func advance(_ current: Sample, prior: Sample, speed: Double) -> Reading {
        guard var candidate = flight else { return Reading(phase: .acquiring) }
        flight = nil
        if speed <= diagonal * 0.6 {
            dwell = Segment(prior)
            _ = settle(current, speed: speed)
            let event = candidate.event(.saccade)
            if event.duration <= 0.125, event.amplitude >= diagonal * 0.035,
                prior.coherent(with: candidate.start), current.coherent(with: candidate.start),
                current.distance(from: candidate.start) >= event.amplitude * 0.7
            {
                return Reading(phase: .saccade, event: event)
            }
            return Reading(phase: .acquiring)
        }
        // Reject a reversal (including a single-frame spike) or prolonged pursuit.
        let a = prior.point
        let begin = candidate.start.point
        let end = current.point
        let dot = (a.x - begin.x) * (end.x - a.x) + (a.y - begin.y) * (end.y - a.y)
        guard dot > 0, current.time - candidate.start.time <= 0.125 else {
            blocked = true
            return Reading(phase: .moving)
        }
        candidate.add(current, speed: speed)
        flight = candidate
        return Reading(phase: .moving)
    }

    private mutating func settle(_ current: Sample, speed: Double) -> Reading {
        guard var window = dwell else {
            dwell = Segment(current)
            return Reading(phase: .acquiring)
        }
        window.add(current, speed: speed)
        guard max(window.spread, window.right.spread, window.left.spread) <= diagonal * 0.025,
            window.separation.spread <= diagonal * 0.05
        else {
            dwell = Segment(current)
            return Reading(phase: .moving)
        }
        dwell = window
        guard window.count >= 4, current.time - window.start.time >= 0.1 - 1e-9 else {
            return Reading(phase: .acquiring)
        }
        return Reading(phase: .fixation, event: window.event(.fixation))
    }
}
