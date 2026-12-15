import Foundation

/// Statistics of a measurement window. The rules are in REQUIREMENTS.md section 3.
enum FrameStatistics {
    /// The nearest-rank percentile: the smallest value that is not less than `fraction` of the values.
    static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank - 1))]
    }

    /// The number of frames in each complete window. The first window starts at `start`. Frames after the last complete window are not counted.
    static func framesPerWindow(_ times: [Double], start: Double, end: Double, window: Double) -> [Int] {
        guard end.isFinite, window > 0, start + window > start else { return [] }
        let ordered = times.filter { $0 >= start && $0 < end }.sorted()
        var counts: [Int] = []
        var index = 0
        // Use the same absolute deadlines as the clock. Subtracting start can lose a complete window.
        var boundary = start + window
        while boundary <= end {
            let first = index
            while index < ordered.count, ordered[index] < boundary { index += 1 }
            counts.append(index - first)
            boundary = start + Double(counts.count + 1) * window
        }
        return counts
    }

    /// Equal neighbors as one item with a count: ["a", "a", "b"] gives "a x2, b x1".
    static func runs(_ values: [String]) -> String {
        var runs: [(String, Int)] = []
        for value in values {
            if runs.last?.0 == value { runs[runs.count - 1].1 += 1 } else { runs.append((value, 1)) }
        }
        return runs.map { "\($0.0) x\($0.1)" }.joined(separator: ", ")
    }

    /// The longest time between two frames that follow each other.
    static func longestGap(_ times: [Double]) -> Double? {
        let sorted = times.sorted()
        return zip(sorted.dropFirst(), sorted).map { $0 - $1 }.max()
    }
}
