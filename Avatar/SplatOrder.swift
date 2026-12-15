/// The draw order of the Gaussians of a splat model.
enum SplatOrder {
    /// The indices of the depths from far to near: a counting sort with the depths in 65536 steps. Two depths in one step keep their source order.
    static func farToNear(_ depths: [Float]) -> [UInt32] {
        guard let low = depths.min(), let high = depths.max() else { return [] }
        let steps = 65535
        let scale = high > low ? Float(steps) / (high - low) : 0
        let keys = depths.map { steps - Int(($0 - low) * scale) }
        var starts = [Int](repeating: 0, count: steps + 2)
        for key in keys {
            starts[key + 1] += 1
        }
        for index in 1..<starts.count {
            starts[index] += starts[index - 1]
        }
        var order = [UInt32](repeating: 0, count: depths.count)
        for (index, key) in keys.enumerated() {
            order[starts[key]] = UInt32(index)
            starts[key] += 1
        }
        return order
    }
}
