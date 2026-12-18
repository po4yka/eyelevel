import CoreGraphics
import Foundation

/// Values in the rendered camera image. Directions refer to the unmirrored source.
struct LightingSample: Sendable {
    enum Metric: String, Codable, CaseIterable {
        case scene, shadows, highlights, redMinusBlue, contrast
        case face, faceShadows, faceHighlights, faceContrast, horizontal, vertical, background
        case left, right, leftDetail, rightDetail, leftContrast, rightContrast, leftBright, rightBright
        case eyeDifference, variation, leftDark, rightDark
    }

    enum Cue: String, Codable, CaseIterable {
        case dark, bright, glare, backlight, leftLight, rightLight, overhead, below, uneven, unstable
    }

    var values = [Metric: Double]()
    var cues = Set<Cue>()

    init?(_ image: CGImage, face: CGRect? = nil, left: EyeSignal? = nil, right: EyeSignal? = nil) {
        let width = 128
        let height = 72
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        let scaled =
            face?.applying(
                .init(
                    scaleX: bounds.width / CGFloat(image.width),
                    y: bounds.height / CGFloat(image.height))
            ).intersection(bounds) ?? .null
        var regions = Regions(box: scaled)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bytes + (y * width + x) * 4
                regions.add(pixel, x: Double(x) + 0.5, y: Double(y) + 0.5)
            }
        }
        withExtendedLifetime(context) {}
        measure(regions)
        eyes(left, right)
    }

    private mutating func measure(_ regions: Regions) {
        let scene = regions.scene
        values = [
            .scene: scene.mean, .contrast: scene.contrast, .redMinusBlue: regions.tint / scene.count,
            .shadows: scene.dark / scene.count, .highlights: scene.bright / scene.count,
        ]
        let face = regions.face
        let subject = face.count >= 1 ? face : scene
        if subject.mean < 48 || subject.dark > subject.count * 0.3 { cues.insert(.dark) }
        if subject.mean > 215 || subject.bright > subject.count * 0.3 { cues.insert(.bright) }
        guard face.count >= 1 else { return }
        values[.face] = face.mean
        values[.faceContrast] = face.contrast
        values[.faceShadows] = face.dark / face.count
        values[.faceHighlights] = face.bright / face.count
        if regions.outside.count >= scene.count * 0.1 {
            values[.background] = regions.outside.mean
            if regions.outside.mean - face.mean >= 48 { cues.insert(.backlight) }
        }
        let horizontal = regions.right.mean - regions.left.mean
        let vertical = regions.bottom.mean - regions.top.mean
        values[.horizontal] = horizontal
        values[.vertical] = vertical
        if abs(horizontal) >= 32 { cues.insert(horizontal > 0 ? .rightLight : .leftLight) }
        if abs(vertical) >= 32 { cues.insert(vertical > 0 ? .below : .overhead) }
    }

    private mutating func eyes(_ left: EyeSignal?, _ right: EyeSignal?) {
        values[.left] = left?.mean
        values[.right] = right?.mean
        values[.leftContrast] = left?.contrast
        values[.rightContrast] = right?.contrast
        values[.leftDetail] = left?.detail
        values[.rightDetail] = right?.detail
        values[.leftDark] = left?.dark
        values[.rightDark] = right?.dark
        values[.leftBright] = left?.bright
        values[.rightBright] = right?.bright
        if max(left?.bright ?? 0, right?.bright ?? 0) >= 0.05 { cues.insert(.glare) }
        if let left, let right {
            let delta = abs(left.mean - right.mean)
            values[.eyeDifference] = delta
            if delta > 42 { cues.insert(.uneven) }
        }
    }
}

private struct Pixels {
    var count = 0.0
    var sum = 0.0
    var squares = 0.0
    var dark = 0.0
    var bright = 0.0
    var mean: Double { sum / count }
    var contrast: Double { sqrt(max(0, squares / count - mean * mean)) }

    mutating func add(_ value: Double) {
        count += 1
        sum += value
        squares += value * value
        if value <= 8 { dark += 1 }
        if value >= 247 { bright += 1 }
    }
}

private struct Regions {
    let box: CGRect
    let inner: CGRect
    var scene = Pixels()
    var face = Pixels()
    var outside = Pixels()
    var left = Pixels()
    var right = Pixels()
    var top = Pixels()
    var bottom = Pixels()
    var tint = 0.0

    init(box: CGRect) {
        self.box = box
        inner =
            box.width >= 8 && box.height >= 8
            ? box.insetBy(dx: box.width * 0.15, dy: box.height * 0.15) : .null
    }

    mutating func add(_ pixel: UnsafePointer<UInt8>, x: Double, y: Double) {
        let red = Double(pixel[0])
        let blue = Double(pixel[2])
        let value = 0.2126 * red + 0.7152 * Double(pixel[1]) + 0.0722 * blue
        tint += red - blue
        scene.add(value)
        guard !inner.isNull else { return }
        let point = CGPoint(x: x, y: y)
        if !box.contains(point) { outside.add(value) }
        guard inner.contains(point) else { return }
        face.add(value)
        if x < inner.midX { left.add(value) } else { right.add(value) }
        if y < inner.midY { top.add(value) } else { bottom.add(value) }
    }
}

/// Detect repeated swings in sampled brightness. A single exposure adjustment is insufficient.
struct LightingHistory {
    private var recent = [(time: Double, value: Double)]()

    mutating func observe(_ sample: inout LightingSample, at time: Double) {
        guard let value = sample.values[.scene], time.isFinite else { return }
        if let last = recent.last, time <= last.time || time - last.time > 1.2 { recent.removeAll() }
        recent.removeAll { time - $0.time > 3 }
        if recent.count == 96 { recent.removeFirst() }
        recent.append((time, value))
        guard recent.count >= 4, let first = recent.first, time - first.time >= 0.8 else { return }
        let levels = recent.map(\.value)
        let high = levels.max() ?? value
        let low = levels.min() ?? value
        sample.values[.variation] = high - low
        guard high - low >= 24 else { return }
        var changes = 0
        var previous = 0
        for level in levels {
            guard level <= low + 6 || level >= high - 6 else { continue }
            let bright = level >= high - 6 ? 1 : -1
            if previous != 0, bright != previous { changes += 1 }
            previous = bright
        }
        if changes >= 3 { sample.cues.insert(.unstable) }
    }
}
