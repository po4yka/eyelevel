import Foundation

struct ClientReceipts<Key: Hashable> {
    private(set) var first: [Key: Double] = [:]
    private(set) var repeated = 0

    init(capacity: Int = 0) {
        first.reserveCapacity(capacity)
    }

    mutating func record(_ key: Key, at time: Double) {
        if first[key] == nil { first[key] = time } else { repeated += 1 }
    }
}

/// Latency and loss use frames that arrive at the host in the interval. Throughput uses first deliveries to the client.
struct ClientWindow {
    let unknown: Int
    let counts: [Int]
    let gap: Double
    let valid: Bool

    init<Key: Hashable, Frame>(
        published: [Key: Frame], received: [Key: Double], interval: Range<Double>, window: Double
    ) {
        let deliveries = received.filter { interval.contains($0.value) }
        let known = deliveries.compactMap { published[$0.key] == nil ? nil : $0.value }
        unknown = deliveries.count - known.count
        valid = unknown == 0 && !known.isEmpty
        let start = interval.lowerBound
        let end = interval.upperBound
        counts = FrameStatistics.framesPerWindow(known, start: start, end: end, window: window)
        gap = FrameStatistics.longestGap([start] + known + [end]) ?? 0
    }
}

struct MeasurementReport {
    let text: String
    let valid: Bool
    var exitStatus: Int32 { valid ? 0 : 1 }

    /// A frame that the host could not prepare fails the run. A count alone does not show in the exit status.
    func failing(hostOutcomes outcomes: [FrameOutcome: Int]) -> Self {
        let failed = [FrameOutcome.renderFailed, .poolFull, .colorUnsupported].reduce(0) { $0 + (outcomes[$1] ?? 0) }
        guard failed > 0 else { return self }
        let reason =
            "FAIL: the host could not prepare \(failed) frames of the complete run (render, output pool or color)"
        return Self(text: text + "\n" + reason, valid: false)
    }

    static func pattern(accepted: Int, refused: Int) -> Self {
        let valid = accepted > 0
        let summary = "test pattern: \(accepted) frames accepted by the sink, \(refused) refused"
        return Self(text: summary + (valid ? "\nPASS" : "\nFAIL: no frame reached the sink"), valid: valid)
    }
}

/// The first callback starts the interval. Only callbacks in that interval affect the report.
struct CaptureWindow {
    let duration: Double
    private(set) var arrivals: [Double] = []
    private(set) var delays: [Double] = []
    private(set) var dropped = 0

    var end: Double? { arrivals.first.map { $0 + duration } }
    var longestGap: Double? {
        guard let end else { return nil }
        return FrameStatistics.longestGap(arrivals + [end])
    }

    mutating func append(at time: Double, delay: Double) {
        if let end, time >= end { return }
        arrivals.append(time)
        delays.append(delay)
    }

    mutating func drop(at time: Double) {
        guard let start = arrivals.first, let end, time >= start, time < end else { return }
        dropped += 1
    }
}

/// Take both readings before allowing the last frames to reach the client.
struct WindowSnapshot<Conditions> {
    let effects: String
    let conditions: Conditions

    init(effects: String, conditions: Conditions, drain: () -> Void) {
        self.effects = effects
        self.conditions = conditions
        drain()
    }
}
