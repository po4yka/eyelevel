import Foundation
import simd

struct IrisPatch {
    let pixels: [UInt8]
    let opening: Double
    var midY: Double = 28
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

        mutating func update(_ patch: IrisPatch?, phase: BlinkPhase, delta: Double) -> IrisReading {
            let last = previous
            previous = nil
            guard let patch else { return IrisReading(state: .missing) }
            if [.closing, .closed, .prolonged].contains(phase) { return IrisReading(state: .blink) }
            guard let detector = IrisDetector(patch.pixels, opening: patch.opening, midY: patch.midY)
            else { return IrisReading(state: .narrow) }
            guard let raw = detector.fit() else { return IrisReading(state: .weak) }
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
        let opening = r.flatMap { a in l.map { b in LidPair(a.opening, b.opening) } }
        let phase = blinks.update(opening, index: index, time: time).phase
        return IrisPair(
            right: right.update(r, phase: phase, delta: delta),
            left: left.update(l, phase: phase, delta: delta), phase: phase)
    }
}
