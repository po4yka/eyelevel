import Foundation

/// Pixel centers in the patch have integer coordinates. The corners are 64 samples apart.
struct IrisFit: Codable, Sendable {
    let x: Double
    let y: Double
    let radius: Double
    let quality: Double

    var u: Double { (x - 47.5) / 64 }
    var v: Double { (y - 31.5) / 64 }
}

/// Search the two lateral arcs of the limbus. Ignore the upper and lower lid edges.
struct IrisDetector {
    private struct Candidate {
        let x: Int
        let y: Int
        let radius: Int
        let score: Double
        let support: Int
        let edge: Double
    }

    private static let arcs = (9...19).map { radius in
        (-6...6).map { step -> Int in
            let dy = step * 2
            guard abs(dy) < radius else { return 0 }
            return Int(sqrt(Double(radius * radius - dy * dy)).rounded())
        }
    }

    private let pixels: [UInt8]
    private let corePenalty: [Double]
    private let gradient: [Double]
    private let rows: ClosedRange<Int>

    init?(_ patch: [UInt8], opening: Double, midY: Double = 28) {
        guard patch.count == 96 * 64, (0.145...0.75).contains(opening), (16...46).contains(midY) else { return nil }
        let half = min(13, Int(opening * 29))
        let middle = Int(midY.rounded())
        rows = (middle - half)...(middle + half)
        var values = [Double](repeating: 0, count: patch.count)
        for row in rows {
            for x in 6...89 {
                let i = row * 96 + x
                let before = Int(patch[i - 2]) + Int(patch[i - 4])
                let after = Int(patch[i + 2]) + Int(patch[i + 4])
                // Bound the contribution of a reflection or a single high-contrast lash.
                values[i] = max(-65, min(65, Double(after - before) / 2))
            }
        }
        gradient = values
        pixels = patch
        corePenalty = Self.penalties(patch, middle: middle)
    }

    /// Compare a small region with the darkest region in the same horizontal band.
    /// Tolerate small changes in luma and avoid selecting a single dark pixel.
    private static func penalties(_ patch: [UInt8], middle: Int) -> [Double] {
        var profile = [Double](repeating: 0, count: 96)
        for x in 24...71 {
            var sum = 0
            var count = 0
            for y in (middle - 3)...(middle + 3) {
                for i in (x - 5)...(x + 5) {
                    let value = patch[y * 96 + i]
                    guard value < 247 else { continue }
                    sum += Int(value)
                    count += 1
                }
            }
            // Ignore small highlights. A mostly saturated window cannot be a dark core.
            profile[x] = count >= 55 ? Double(sum) / Double(count) : 255
        }
        let minimum = profile[24...71].min() ?? 0
        return profile.map { max(0, $0 - minimum - 5) }
    }

    private func evaluate(_ x: Int, _ y: Int, _ radius: Int) -> Candidate {
        var left = 0.0
        var right = 0.0
        var paired = 0
        var contrast = 0.0
        for (step, dx) in Self.arcs[radius - 9].enumerated() where dx > 0 {
            let row = y + 2 * (step - 6)
            guard rows.contains(row) else { continue }
            let i = 96 * row + x
            let a = -gradient[i - dx]
            let b = gradient[i + dx]
            left += max(-10, a)
            right += max(-10, b)
            if min(a, b) >= 7 { paired += 1 }
            let inner = Int(pixels[i - 4]) + Int(pixels[i + 4])
            let outer = Int(pixels[i - dx - 3]) + Int(pixels[i + dx + 3])
            contrast += max(-45, min(45, Double(outer - inner) * 0.5))
        }
        let edge = 0.85 * min(left, right) + 0.15 * max(left, right) + Double(paired) * 6
        // A soft radius prior breaks ties between a limbus and a short lash arc.
        let score = edge - 3 * corePenalty[x] + 0.15 * contrast - 1.5 * Double((radius - 15) * (radius - 15))
        return Candidate(x: x, y: y, radius: radius, score: score, support: paired, edge: edge)
    }

    private func coarse() -> Candidate {
        var best = evaluate(48, 28, 14)
        for x in stride(from: 28, through: 68, by: 2) {
            for y in stride(from: 18, through: 42, by: 4) {
                for r in stride(from: 10, through: 18, by: 2) {
                    let test = evaluate(x, y, r)
                    if test.score > best.score { best = test }
                }
            }
        }
        return best
    }

    /// The two short arcs constrain height less than width. Weight their visible rows.
    private func vertical(_ center: SIMD3<Double>) -> Double {
        let x = Int(center.x.rounded())
        let r = Int(center.z.rounded())
        var weighted = 0.0
        var total = 0.0
        for row in rows {
            let i = row * 96 + x
            let a = max(-gradient[i - r], -gradient[i - r + 2])
            let b = max(gradient[i + r], gradient[i + r - 2])
            let weight = max(0, min(a, b))
            weighted += Double(row) * weight
            total += weight
        }
        guard total > 0 else { return center.y }
        return 0.1 * center.y + 0.9 * weighted / total
    }

    /// A partly hidden lateral arc can pull a narrow fit toward the nose.
    /// Require the exposed side to be brighter and the measured center to agree.
    private func lateralShift(_ center: SIMD3<Double>, perspective: Double) -> Double {
        guard perspective != 0, center.z < 16 else { return 0 }
        let side = perspective > 0 ? 1.0 : -1.0
        let offset = (center.x - 47.5) * side
        guard offset > 0 else { return 0 }
        let left = Int((center.x - 1.2 * center.z).rounded())
        let right = Int((center.x + 1.2 * center.z).rounded())
        let middle = (rows.lowerBound + rows.upperBound) / 2
        var difference = 0
        for row in (middle - 4)...(middle + 4) {
            difference += Int(pixels[row * 96 + left]) - Int(pixels[row * 96 + right])
        }
        let contrast = min(1, max(0, (side * Double(difference) / 9 - 10) / 25))
        return perspective * contrast * min(1, offset / 5) * min(3, 16 - center.z)
    }

    func fit(perspective: Double = 0) -> IrisFit? {
        let seed = coarse()
        var candidates = [Candidate]()
        for x in (seed.x - 2)...(seed.x + 2) {
            for y in (seed.y - 4)...(seed.y + 4) {
                for r in max(9, seed.radius - 2)...min(19, seed.radius + 2) {
                    candidates.append(evaluate(x, y, r))
                }
            }
        }
        guard let peak = candidates.max(by: { $0.score < $1.score }),
            peak.support >= 3, peak.score >= 80
        else { return nil }
        var sum = SIMD3<Double>.zero
        var total = 0.0
        for item in candidates where item.score > 0.72 * peak.score {
            let weight = pow(item.score / peak.score, 10)
            sum += SIMD3(Double(item.x), Double(item.y), Double(item.radius)) * weight
            total += weight
        }
        let center = sum / total
        let quality = min(1, min(peak.score, peak.edge) / 600) * min(1, Double(peak.support) / 6)
        return IrisFit(
            x: center.x + lateralShift(center, perspective: perspective), y: vertical(center), radius: center.z,
            quality: quality)
    }
}
