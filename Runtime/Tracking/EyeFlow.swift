import CoreGraphics
import Foundation
import simd

/// Luma from the single binocular crop. Alpha zero is outside the source.
struct EyePlane {
    static let width = 256
    static let height = 128
    let pixels: [Int16]

    init?(_ image: CGImage) {
        guard image.width == Self.width, image.height == Self.height,
            image.bitsPerPixel == 32, image.bytesPerRow == Self.width * 4,
            let data = image.dataProvider?.data, CFDataGetLength(data) == image.bytesPerRow * image.height,
            let bytes = CFDataGetBytePtr(data)
        else { return nil }
        var luma = [Int16]()
        luma.reserveCapacity(Self.width * Self.height)
        for p in stride(from: 0, to: CFDataGetLength(data), by: 4) {
            let value = Int(bytes[p]) + 2 * Int(bytes[p + 1]) + Int(bytes[p + 2])
            luma.append(bytes[p + 3] == 255 ? Int16(value / 4) : -1)
        }
        pixels = luma
    }

    init?(pixels: [Int16]) {
        guard pixels.count == Self.width * Self.height else { return nil }
        self.pixels = pixels
    }

    /// Zero-mean normalized correlation on a sparse 13 by 13 patch.
    private func correlation(_ a: Int, _ other: Self, _ b: Int) -> Double {
        var x = 0
        var y = 0
        var xx = 0
        var yy = 0
        var xy = 0
        for dy in stride(from: -6, through: 6, by: 2) {
            for dx in stride(from: -6, through: 6, by: 2) {
                let offset = dy * Self.width + dx
                let u = Int(pixels[a + offset])
                let v = Int(other.pixels[b + offset])
                if u < 0 || v < 0 { return -1 }
                x += u
                y += v
                xx += u * u
                yy += v * v
                xy += u * v
            }
        }
        let varX = 49 * xx - x * x
        let varY = 49 * yy - y * y
        guard min(varX, varY) > 49 * 49 * 9 else { return -1 }
        return Double(49 * xy - x * y) / sqrt(Double(varX) * Double(varY))
    }

    private typealias Pixel = SIMD2<Int>

    private func locate(_ origin: Pixel, in target: Self, near start: Pixel, range: Int) -> (ImagePoint, Double) {
        let a = origin.y * Self.width + origin.x
        func score(_ p: Pixel) -> Double {
            guard (6..<(Self.width - 6)).contains(p.x), (6..<(Self.height - 6)).contains(p.y) else { return -1 }
            return correlation(a, target, p.y * Self.width + p.x)
        }
        var best = start
        var peak = score(start)
        for y in -range...range {
            for x in -range...range {
                let p = start &+ Pixel(x, y)
                let value = score(p)
                if value > peak {
                    best = p
                    peak = value
                }
            }
        }
        func refine(_ direction: Pixel) -> Double {
            let before = score(best &- direction)
            let after = score(best &+ direction)
            let curvature = 2 * peak - before - after
            guard curvature > 0.0001, min(before, after) > -1 else { return 0 }
            return min(0.5, max(-0.5, (after - before) / (2 * curvature)))
        }
        let point = ImagePoint(best) + ImagePoint(refine(Pixel(1, 0)), refine(Pixel(0, 1)))
        return (point, peak)
    }

    func flow(to target: Self) -> EyeFlow? {
        var matches = [EyeFlow.Match]()
        for y in [34, 64, 91] {
            for x in [42, 68, 94, 162, 188, 214] {
                // Never track the pupils or the centers of the moving lids.
                if y == 64 && (x == 68 || x == 188) { continue }
                let point = Pixel(x, y)
                let (next, score) = locate(point, in: target, near: point, range: 12)
                guard score >= 0.72 else { continue }
                let end = Pixel(Int(next.x.rounded()), Int(next.y.rounded()))
                let (back, reverse) = target.locate(end, in: self, near: point, range: 4)
                guard reverse >= 0.7, simd_distance(back, ImagePoint(point)) < 1.6 else { continue }
                let half = ImagePoint(repeating: 0.5)
                matches.append(.init(from: ImagePoint(point) + half, to: next + half, score: min(score, reverse)))
            }
        }
        return EyeFlow(matches)
    }
}

/// Robust two-dimensional similarity fit. Both sides must supply evidence.
struct EyeFlow {
    struct Match {
        let from: ImagePoint
        let to: ImagePoint
        let score: Double
    }

    private struct Transform {
        let origin: ImagePoint
        let destination: ImagePoint
        let coefficients: ImagePoint

        init?(_ matches: [Match]) {
            let count = Double(matches.count)
            guard count >= 2 else { return nil }
            let a = matches.reduce(ImagePoint.zero) { $0 + $1.from } / count
            let b = matches.reduce(ImagePoint.zero) { $0 + $1.to } / count
            var sum = ImagePoint.zero
            var norm = 0.0
            for match in matches {
                let p = match.from - a
                let q = match.to - b
                sum += ImagePoint(simd_dot(p, q), p.x * q.y - p.y * q.x)
                norm += simd_length_squared(p)
            }
            guard norm > 1 else { return nil }
            origin = a
            destination = b
            coefficients = sum / norm
        }

        func apply(_ point: ImagePoint) -> ImagePoint {
            let v = point - origin
            return destination + v * coefficients.x + ImagePoint(-v.y, v.x) * coefficients.y
        }
    }

    private let transform: Transform
    let support: Int
    let quality: Double

    init?(_ matches: [Match]) {
        guard matches.count >= 5 else { return nil }
        var inliers = [Match]()
        for a in matches where a.from.x < 128 {
            for b in matches where b.from.x >= 128 {
                guard let model = Transform([a, b]) else { continue }
                let group = matches.filter { simd_distance(model.apply($0.from), $0.to) <= 2.5 }
                if group.count > inliers.count { inliers = group }
            }
        }
        let right = inliers.count { $0.from.x < 128 }
        guard inliers.count >= max(5, (matches.count + 1) / 2), min(right, inliers.count - right) >= 2,
            let fit = Transform(inliers), (0.88...1.12).contains(simd_length(fit.coefficients)),
            abs(fit.coefficients.y) < 0.15
        else { return nil }
        transform = fit
        support = inliers.count
        quality = inliers.reduce(0.0) { $0 + $1.score } / Double(matches.count)
    }

    func apply(_ pair: EyeAnchors) -> EyeAnchors {
        EyeAnchors(first: transform.apply(pair.first), second: transform.apply(pair.second))
    }
}
