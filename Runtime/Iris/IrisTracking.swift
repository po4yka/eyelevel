import Foundation
import simd

struct IrisPatch {
    let pixels: [UInt8]
    let opening: Double
    var midY: Double = 28
    var contour: [SIMD2<Double>] = []

    var sourceWidth: Double?

    /// Intersect the vertical line through the fit with the ordered lid polygon.
    func contains(_ fit: IrisFit) -> Bool {
        guard var a = contour.last else { return true }
        var low = Double.infinity
        var high = -Double.infinity
        for b in contour {
            defer { a = b }
            guard (a.x <= fit.x) != (b.x <= fit.x) else { continue }
            let y = a.y + (fit.x - a.x) * (b.y - a.y) / (b.x - a.x)
            low = min(low, y)
            high = max(high, y)
        }
        return fit.y >= low && fit.y <= high
    }
}

struct IrisReading: Encodable, Sendable {
    enum State: String, Encodable {
        case missing, blink, narrow, weak, visible
    }
    let state: State
    var raw: IrisFit?
    var fit: IrisFit?
    var motion: SIMD2<Double>?
}

struct IrisPair: Encodable, Sendable {
    let right: IrisReading
    let left: IrisReading
    let phase: BlinkPhase
}

struct IrisTracking {
    private struct Eye {
        var previous: IrisFit?

        mutating func update(_ patch: IrisPatch?, phase: BlinkPhase, delta: Double, perspective: Double) -> IrisReading
        {
            let last = previous
            previous = nil
            guard let patch else { return IrisReading(state: .missing) }
            if [.closing, .closed, .prolonged].contains(phase) { return IrisReading(state: .blink) }
            if phase == .reopening && patch.opening < 0.22 { return IrisReading(state: .narrow) }
            guard let detector = IrisDetector(patch.pixels, opening: patch.opening, midY: patch.midY)
            else { return IrisReading(state: .narrow) }
            guard let raw = detector.fit(perspective: perspective), patch.contains(raw) else {
                return IrisReading(state: .weak)
            }
            guard let last, delta > 0, delta <= 0.1 else {
                previous = raw
                return IrisReading(state: .visible, raw: raw, fit: raw)
            }
            let shift = SIMD2(raw.x - last.x, raw.y - last.y)
            let speed = simd_length(shift) / delta
            let weight = 1 - exp(-delta * (16 + 0.5 * speed))
            let fit = IrisFit(
                x: last.x + shift.x * weight, y: last.y + shift.y * weight,
                radius: last.radius + (raw.radius - last.radius) * weight, quality: raw.quality)
            guard patch.contains(fit) else {
                previous = raw
                return IrisReading(state: .visible, raw: raw, fit: raw)
            }
            previous = fit
            return IrisReading(state: .visible, raw: raw, fit: fit, motion: shift * weight / 64)
        }
    }

    private var right = Eye()
    private var left = Eye()
    private var lastIndex: Int?
    private var lastTime: Double?
    private var blinks: BlinkDetector
    private let input: BlinkDetector.Input

    init(input: BlinkDetector.Input) {
        self.input = input
        blinks = BlinkDetector(input: input)
    }

    mutating func update(right r: IrisPatch?, left l: IrisPatch?, index: Int, time: Double, reset: Bool) -> IrisPair {
        if reset || lastIndex != index - 1 { self = Self(input: input) }
        let delta = time - (lastTime ?? time)
        lastTime = time
        lastIndex = index
        let r = input == .vision && (r?.opening ?? 0) > 0.55 ? nil : r
        let l = input == .vision && (l?.opening ?? 0) > 0.55 ? nil : l
        let opening = r.flatMap { a in l.map { b in LidPair(a.opening, b.opening) } }
        let phase = blinks.update(opening, index: index, time: time).phase
        let perspective = Self.perspective(r, l)
        return IrisPair(
            right: right.update(r, phase: phase, delta: delta, perspective: min(0, perspective)),
            left: left.update(l, phase: phase, delta: delta, perspective: max(0, perspective)), phase: phase)
    }

    /// A positive value identifies the narrower eye on image right.
    private static func perspective(_ right: IrisPatch?, _ left: IrisPatch?) -> Double {
        guard let a = right?.sourceWidth, let b = left?.sourceWidth,
            a.isFinite, b.isFinite, min(a, b) > 0
        else { return 0 }
        let ratio = max(a, b) / min(a, b)
        return (a > b ? 1 : -1) * min(1, max(0, (ratio - 1.06) / 0.06))
    }
}
