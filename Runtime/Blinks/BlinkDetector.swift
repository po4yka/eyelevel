import Foundation
import simd

/// Image left is the subject's right eye in the unmirrored frame.
struct LidPair: Codable, Sendable {
    let right: Double
    let left: Double

    var mean: Double { (right + left) / 2 }
    var lower: Double { min(right, left) }
    var upper: Double { max(right, left) }

    init(_ right: Double, _ left: Double) {
        self.right = right
        self.left = left
    }

    func combined(_ other: Self, _ transform: (Double, Double) -> Double) -> Self {
        Self(transform(right, other.right), transform(left, other.left))
    }

    func closure(relativeTo expected: Self) -> Self {
        combined(expected) { max(0, min(1, 1 - $0 / $1)) }
    }

    static func measure(_ contours: [[CGPoint]]) -> Self? {
        guard let anchors = try? EyeAnchors(contours: contours) else { return nil }
        let axis = simd_normalize(anchors.second - anchors.first)
        let openings = contours.compactMap { contour -> (Double, Double)? in
            let points = contour.map { ImagePoint($0.x, $0.y) }
            let sorted = points.sorted { simd_dot($0, axis) < simd_dot($1, axis) }
            guard let first = sorted.first, let last = sorted.last else { return nil }
            let width = simd_distance(first, last)
            guard width >= 8 else { return nil }
            let normal = ImagePoint(first.y - last.y, last.x - first.x) / width
            let heights = points.map { simd_dot($0 - first, normal) }
            guard let low = heights.min(), let high = heights.max() else { return nil }
            return ((first.x + last.x) / 2, (high - low) / width)
        }.sorted { $0.0 < $1.0 }
        guard openings.count == 2 else { return nil }
        return Self(openings[0].1, openings[1].1)
    }
}

enum BlinkPhase: String, Codable {
    case unavailable, acquiring, open, narrowing, asymmetric, closing, closed, reopening, prolonged
}

struct BlinkEvent: Codable, Sendable {
    let onset: Int
    let peak: Int
    let offset: Int
    let duration: Double
    let depth: Double
}

struct BlinkReading: Codable, Sendable {
    let phase: BlinkPhase
    let closure: LidPair?
    let event: BlinkEvent?

    init(_ phase: BlinkPhase, _ closure: LidPair? = nil, event: BlinkEvent? = nil) {
        self.phase = phase
        self.closure = closure
        self.event = event
    }
}

/// One causal detector per stream. No event is final until both eyes reopen.
struct BlinkDetector {
    enum Input: String, Sendable {
        case measurements = "Stored openings"
        case vision = "Vision"
    }

    private let input: Input

    init(input: Input) { self.input = input }

    private struct Sample {
        let index: Int
        let time: Double
        let opening: LidPair
    }

    private struct Candidate {
        let start: Sample
        let baseline: LidPair
        var peak: Int
        var depth: Double
        var deep: Bool
        var minimum: Double
    }

    private var history = [Sample]()
    private var candidate: Candidate?
    private var previous: Sample?
    private var prolonged = false
    /// The lowest mean opening of the sustained closure.
    private var closedMinimum = 0.0
    private var reference: LidPair?
    private var refractoryUntil = -Double.infinity

    mutating func update(_ opening: LidPair?, index: Int, time: Double, reset: Bool = false) -> BlinkReading {
        // A malformed contour must not become the open reference.
        let limit = input == .vision ? 0.55 : 1.0
        guard let opening, time.isFinite, (0...limit).contains(opening.right), (0...limit).contains(opening.left) else {
            self = BlinkDetector(input: input)
            return BlinkReading(.unavailable)
        }
        if reset || discontinuous(index, time) { self = BlinkDetector(input: input) }
        let sample = Sample(index: index, time: time, opening: opening)
        defer {
            previous = sample
            history.append(sample)
            if history.count > 32 { history.removeFirst() }
        }
        history.removeAll { time - $0.time > 0.15 }
        if let candidate { return advance(candidate, sample) }
        guard let last = previous, let reference else {
            self.reference = opening
            return BlinkReading(.acquiring)
        }
        let recent = recentPair() ?? opening
        let closure = opening.closure(relativeTo: reference.combined(LidPair(0.1, 0.1), max))
        let drop = opening.closure(relativeTo: recent.combined(LidPair(0.1, 0.1), max))
        if prolonged {
            if closure.mean > 0.32 {
                guard reopened(opening) else { return BlinkReading(.prolonged, closure) }
                return rebase(sample)
            }
            prolonged = false
        }
        if time >= refractoryUntil, recent.lower >= 0.15, recent.mean >= 0.19, drop.mean >= 0.43, drop.lower >= 0.25 {
            candidate = Candidate(
                start: sample, baseline: recent, peak: index, depth: drop.mean, deep: isDeep(drop, opening),
                minimum: opening.mean)
            return BlinkReading(drop.lower >= 0.6 ? .closed : .closing, drop)
        }
        let dt = time - last.time
        self.reference = reference.combined(opening) { old, new in
            old + (new - old) * (1 - exp(-dt / (new > old ? 0.08 : 0.65)))
        }
        if closure.upper > 0.48 && closure.lower < 0.22 { return BlinkReading(.asymmetric, closure) }
        return BlinkReading(closure.mean > 0.22 ? .narrowing : .open, closure)
    }

    private func discontinuous(_ index: Int, _ time: Double) -> Bool {
        guard let previous else { return false }
        return index != previous.index + 1 || time <= previous.time || time - previous.time > 0.1
    }

    private func clearlyOpen(_ opening: LidPair) -> Bool {
        opening.lower >= 0.18 && opening.mean >= 0.21
    }

    /// The frozen reference can be wider than the eyes are now. Then the eyes are open again when they pass the limits that start a blink and the closure was that much lower.
    private mutating func reopened(_ opening: LidPair) -> Bool {
        closedMinimum = min(closedMinimum, opening.mean)
        return clearlyOpen(opening)
            || opening.lower >= 0.15 && opening.mean >= 0.19 && closedMinimum <= (1 - 0.43) * opening.mean
    }

    private mutating func rebase(_ sample: Sample) -> BlinkReading {
        prolonged = false
        history.removeAll(keepingCapacity: true)
        reference = sample.opening
        return BlinkReading(.open, LidPair(0, 0))
    }

    /// Never combine the widest openings from two different frames.
    private func recentPair() -> LidPair? {
        var best: LidPair?
        var second: LidPair?
        for sample in history {
            let pair = sample.opening
            if pair.lower > (best?.lower ?? -1) {
                second = best
                best = pair
            } else if pair.lower > (second?.lower ?? -1) {
                second = pair
            }
        }
        if let best, let second, best.lower > second.lower * 1.5, history.count >= 3 {
            return second
        }
        return best
    }

    private func isDeep(_ closure: LidPair, _ opening: LidPair) -> Bool {
        switch input {
        case .measurements:
            closure.mean >= 0.56 && closure.lower >= 0.52 && opening.mean <= 0.11
        case .vision:
            closure.mean >= 0.48 && closure.lower >= 0.42 && opening.mean <= 0.18
        }
    }

    private mutating func advance(_ active: Candidate, _ sample: Sample) -> BlinkReading {
        var state = active
        let closure = sample.opening.closure(relativeTo: state.baseline)
        let duration = sample.time - state.start.time
        if duration > 0.45 {
            candidate = nil
            if clearlyOpen(sample.opening) { return rebase(sample) }
            prolonged = closure.mean >= 0.38 || closure.upper >= 0.54
            closedMinimum = min(state.minimum, sample.opening.mean)
            return BlinkReading(prolonged ? .prolonged : .open, closure)
        }
        if closure.mean < 0.38 && closure.upper < 0.54 {
            candidate = nil
            guard duration >= 0.025, sample.opening.mean >= 0.15, state.deep,
                sample.index - state.start.index >= 2 || state.depth >= 0.7
            else { return BlinkReading(.narrowing, closure) }
            refractoryUntil = sample.time + 0.06
            let event = BlinkEvent(
                onset: state.start.index, peak: state.peak, offset: sample.index,
                duration: duration, depth: state.depth)
            return BlinkReading(.reopening, closure, event: event)
        }
        if closure.mean > state.depth {
            state.peak = sample.index
            state.depth = closure.mean
        }
        state.minimum = min(state.minimum, sample.opening.mean)
        state.deep = state.deep || isDeep(closure, sample.opening)
        candidate = state
        if closure.mean < state.depth - 0.09 { return BlinkReading(.reopening, closure) }
        return BlinkReading(closure.lower >= 0.55 ? .closed : .closing, closure)
    }
}
