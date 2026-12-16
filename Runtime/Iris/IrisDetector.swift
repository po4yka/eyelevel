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
    }

    private static let arcs = (9...19).map { radius in
        (-6...6).map { step -> Int in
            let dy = step * 2
            guard abs(dy) < radius else { return 0 }
            return Int(sqrt(Double(radius * radius - dy * dy)).rounded())
        }
    }

    private let gradient: [Double]
    private let rows: ClosedRange<Int>

    init?(_ patch: [UInt8], opening: Double, midY: Double = 28) {
        guard patch.count == 96 * 64, (0.145...0.75).contains(opening), (16...46).contains(midY) else { return nil }
        let half = min(13, Int(opening * 29))
        let middle = Int(midY.rounded())
        rows = (middle - half)...(middle + half)
        var values = [Double](repeating: 0, count: patch.count)
        for row in rows {
            for x in 12...83 {
                let i = row * 96 + x
                let before = Int(patch[i - 2]) + Int(patch[i - 4])
                let after = Int(patch[i + 2]) + Int(patch[i + 4])
                // Bound the contribution of a reflection or a single high-contrast lash.
                values[i] = max(-65, min(65, Double(after - before) / 2))
            }
        }
        gradient = values
    }

    private func evaluate(_ x: Int, _ y: Int, _ radius: Int) -> Candidate {
        var left = 0.0
        var right = 0.0
        var paired = 0
        for (step, dx) in Self.arcs[radius - 9].enumerated() where dx > 0 {
            let row = y + 2 * (step - 6)
            guard rows.contains(row) else { continue }
            let i = 96 * row + x
            let a = -gradient[i - dx]
            let b = gradient[i + dx]
            left += max(-10, a)
            right += max(-10, b)
            if min(a, b) >= 7 { paired += 1 }
        }
        let score = 0.65 * min(left, right) + 0.35 * max(left, right) + Double(paired) * 6
        return Candidate(x: x, y: y, radius: radius, score: score, support: paired)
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
        return 0.4 * center.y + 0.6 * weighted / total
    }

    func fit() -> IrisFit? {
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
        let quality = min(1, peak.score / 600) * min(1, Double(peak.support) / 6)
        return IrisFit(x: center.x, y: vertical(center), radius: center.z, quality: quality)
    }
}
