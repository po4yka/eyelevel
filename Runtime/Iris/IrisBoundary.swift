import Foundation

/// Opposite edge pairs yield horizontal chords even when the lids hide both poles.
struct IrisBoundary {
    private struct Chord {
        let x: Double
        let y: Double
        let half: Double
    }

    private let chords: [Chord]

    init(pixels: [UInt8], rows: ClosedRange<Int>, seed: SIMD3<Double>) {
        let x = Int(seed.x.rounded())
        let r = Int(seed.z.rounded())
        chords = rows.compactMap { row in
            let i = row * 96 + x
            guard let left = Self.edge(pixels, start: i, side: -1, radius: r),
                let right = Self.edge(pixels, start: i, side: 1, radius: r),
                abs(left - right) <= 5
            else { return nil }
            return Chord(x: Double(x) + (right - left) / 2, y: Double(row), half: (left + right) / 2)
        }
    }

    /// Center the edge on the strongest outward transition. Limit the influence of highlights.
    private static func edge(_ pixels: [UInt8], start: Int, side: Int, radius: Int) -> Double? {
        let room = side > 0 ? 95 - start % 96 : start % 96
        let range = max(4, radius - 7)...min(room - 7, radius + 4)
        func rise(_ d: Int) -> Int {
            Int(pixels[start + side * (d + 1)]) - Int(pixels[start + side * d])
        }
        var peak = range.lowerBound
        var strength = 0
        for d in range {
            let value = rise(d - 1) + rise(d) + rise(d + 1)
            if value > strength {
                strength = value
                peak = d
            }
        }
        guard strength >= 9 else { return nil }
        var total = 0.0
        var sum = 0.0
        for d in (peak - 2)...(peak + 2) {
            let weight = Double(max(0, rise(d)))
            sum += (Double(d) + 0.5) * weight
            total += weight
        }
        let distance = sum / total
        let edge = start + side * Int(distance.rounded(.down))
        // Check contrast beyond the samples that selected the peak.
        let contrast = (3...5).reduce(0) { result, d in
            result + Int(pixels[edge + side * d]) - Int(pixels[edge - side * d])
        }
        return contrast >= 21 ? distance : nil
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
    }

    /// An iris widens between the outer rows. A shadow with straight edges does not.
    private func curved(_ rows: [Chord], span: Double) -> Bool {
        let n = max(1, rows.count / 4)
        let left = rows.prefix(n)
        let right = rows.suffix(n)
        let middle = rows.dropFirst(n).dropLast(n)
        func mean(_ group: ArraySlice<Chord>) -> SIMD2<Double> {
            group.reduce(SIMD2<Double>.zero) { $0 + SIMD2($1.y, $1.half) } / Double(group.count)
        }
        let a = mean(left)
        let b = mean(right)
        let m = mean(middle)
        let line = a.y + (b.y - a.y) * (m.x - a.x) / (b.x - a.x)
        return m.y - line > max(0.12, span * span / 650)
    }

    /// For a circle, halfWidth² + y² is linear in y with slope twice the center height.
    /// Use widely separated rows and the median slope to resist short lashes.
    func refine(_ seed: SIMD3<Double>) -> SIMD3<Double>? {
        guard chords.count >= 5 else { return nil }
        let x = median(chords.map(\.x))
        let aligned = chords.filter { abs($0.x - x) <= 1.25 }
        guard let first = aligned.first, let last = aligned.last, aligned.count >= 5,
            last.y - first.y >= 6
        else { return nil }
        guard curved(aligned, span: last.y - first.y) else { return nil }
        let span = max(4, (last.y - first.y) / 2)
        var estimates = [Double]()
        for a in aligned {
            for b in aligned where b.y - a.y >= span {
                estimates.append((a.y + b.y + (b.half * b.half - a.half * a.half) / (b.y - a.y)) / 2)
            }
        }
        let y = median(estimates)
        let radii = aligned.map { hypot($0.half, $0.y - y) }
        let radius = median(radii)
        let inliers = radii.filter { abs($0 - radius) <= 1.1 }
        guard (8.5...19.5).contains(radius), abs(y - seed.y) <= 8,
            inliers.count * 3 >= aligned.count * 2
        else { return nil }
        return SIMD3(x, y, radius)
    }
}
