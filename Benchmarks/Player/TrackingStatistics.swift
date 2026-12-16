import Foundation

struct RecentMeasurements {
    private var values = [Double]()
    private var cursor = 0
    mutating func append(_ value: Double) {
        if values.count < 4096 {
            values.append(value)
        } else {
            values[cursor] = value
            cursor = (cursor + 1) % 4096
        }
    }
    var distribution: String {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return "n/a" }
        return String(format: "%.2f/%.2f", sorted[sorted.count / 2], sorted[sorted.count * 95 / 100])
    }
}
