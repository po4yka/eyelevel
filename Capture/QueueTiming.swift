import Foundation
import os

/// Keep only token addresses and host times. The callback never reads or retains the sample.
final class QueueTiming: Sendable {
    struct Pending {
        private var times: [UInt: Double] = [:]
        private(set) var discarded = 0

        mutating func insert(_ token: UInt, at time: Double) {
            if times.count >= 128 {
                discarded += times.count
                times.removeAll(keepingCapacity: true)
            }
            if times.updateValue(time, forKey: token) != nil { discarded += 1 }
        }

        mutating func take(_ token: UInt) -> Double? { times.removeValue(forKey: token) }
        var unused: Int { discarded + times.count }
    }

    let signal: DispatchSourceUserDataAdd
    private let pending = OSAllocatedUnfairLock(initialState: Pending())

    init(queue: DispatchQueue) {
        signal = DispatchSource.makeUserDataAddSource(queue: queue)
        signal.activate()
    }

    func notify(_ token: UnsafeMutableRawPointer?, at time: Double) {
        if let token {
            let key = UInt(bitPattern: token)
            pending.withLock { $0.insert(key, at: time) }
        }
        signal.add(data: 1)
    }

    func take(_ token: UnsafeRawPointer) -> Double? {
        let key = UInt(bitPattern: token)
        return pending.withLock { $0.take(key) }
    }
    var unused: Int { pending.withLock { $0.unused } }
}

/// The serial reader collects fixed-size histograms. The last bin includes all larger values.
struct QueueReadings {
    struct Distribution {
        private var bins = [Int](repeating: 0, count: 20_001)
        private(set) var count = 0
        private(set) var maximum = 0.0

        mutating func add(_ seconds: Double) {
            guard seconds.isFinite, seconds >= 0 else { return }
            bins[Int(min(20_000, seconds * 100_000))] += 1
            maximum = max(maximum, seconds)
            count += 1
        }

        var report: String {
            guard count >= 1 else { return "unavailable" }
            var cumulative = 0
            for (index, value) in bins.enumerated() {
                cumulative += value
                if cumulative * 100 >= count * 95 {
                    let p95 = index == 20_000 ? ">=200" : String(format: "%.2f", Double(index) / 100)
                    return p95 + String(format: " / %.3f", maximum * 1000)
                }
            }
            return "unavailable"
        }
    }

    private(set) var depth = 0
    private(set) var backlog = 0
    private(set) var unmatched = 0
    private(set) var before = Distribution()
    private(set) var wait = Distribution()

    mutating func observe(depth: Int, pts: Double, notified: Double?, removed: Double) {
        self.depth = max(self.depth, depth)
        if depth > 1 { backlog += 1 }
        guard let notified, pts.isFinite, notified >= pts, removed >= notified else {
            unmatched += 1
            return
        }
        before.add(notified - pts)
        wait.add(removed - notified)
    }

    var report: String {
        """
        CMIO peak depth \(depth), reads with backlog \(backlog), timed \(wait.count), unmatched \(unmatched)
        CMIO capture to notification, ms p95/max: \(before.report)
        CMIO notification to dequeue, ms p95/max: \(wait.report)
        """
    }
}
