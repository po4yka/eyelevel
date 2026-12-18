import Foundation

/// Calibrated, normalized screen coordinates before display smoothing.
struct GazeTrace {
    enum Eye: String, CaseIterable, Sendable {
        case binocular = "Both eyes"
        case right = "Right eye"
        case left = "Left eye"
    }

    struct Sample: Decodable, Sendable {
        let time: Double
        let reset: Bool
        let right, left: CGPoint?

        func position(_ eye: Eye) -> CGPoint? {
            switch eye {
            case .right: return right
            case .left: return left
            case .binocular:
                guard let right, let left else { return nil }
                return .init(x: right.x / 2 + left.x / 2, y: right.y / 2 + left.y / 2)
            }
        }
    }

    struct Vertex: Sendable {
        let point: CGPoint
        let time: Double
        let connected: Bool
        var seconds = 0.0
    }

    let vertices: [Vertex]
    let seconds: Double
    let offscreen: Int
    let missing: Int

    init(_ samples: ArraySlice<Sample>, eye: Eye) {
        var points = [Vertex]()
        var previous: Double?
        var outside = 0
        var absent = 0
        var total = 0.0
        for sample in samples {
            guard let point = sample.position(eye) else {
                absent += 1
                previous = nil
                continue
            }
            guard (0...1).contains(point.x), (0...1).contains(point.y) else {
                outside += 1
                previous = nil
                continue
            }
            let dt = sample.time - (previous ?? sample.time)
            let connect = !sample.reset && dt > 0 && dt <= 0.1
            if connect {
                points[points.count - 1].seconds += dt / 2
                total += dt
            }
            points.append(Vertex(point: point, time: sample.time, connected: connect, seconds: connect ? dt / 2 : 0))
            previous = sample.time
        }
        vertices = points
        seconds = total
        offscreen = outside
        missing = absent
    }

    static func valid(_ samples: [Sample], frames: Int, paired: Int, duration: Double) -> Bool {
        guard samples.count == frames else { return false }
        var count = 0
        var previous = -1.0
        for sample in samples {
            guard sample.time.isFinite, sample.time > previous,
                [sample.right, sample.left].compactMap({ $0 }).allSatisfy({ $0.x.isFinite && $0.y.isFinite })
            else { return false }
            if sample.right != nil && sample.left != nil { count += 1 }
            previous = sample.time
        }
        return count == paired && (samples.first?.time ?? 0) == 0 && (samples.last?.time ?? 0) == duration
    }
}

/// Keep a short history, even if timestamps stall or the producer runs faster than expected.
struct GazeHistory {
    private(set) var samples = [GazeTrace.Sample]()

    private(set) var fixations = [GazeEvent]()

    mutating func append(_ sample: GazeTrace.Sample, event: GazeEvent? = nil) {
        if let last = samples.last, sample.time <= last.time {
            samples.removeAll(keepingCapacity: true)
            fixations.removeAll(keepingCapacity: true)
        }
        samples.append(sample)
        let expired = samples.prefix { sample.time - $0.time > 10 }.count
        samples.removeFirst(max(expired, samples.count - 600))
        if let event, event.kind == .fixation {
            if fixations.last?.start == event.start { fixations.removeLast() }
            fixations.append(event)
        }
        if let start = samples.first?.time {
            fixations.removeFirst(fixations.prefix { $0.end <= start }.count)
        }
    }
}
