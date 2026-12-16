import Foundation
import os

/// Keep constant space even in a day-long run. Sample independently of frame delivery.
final class MemorySampler: Sendable {
    struct Samples {
        var peak: UInt64 = 0
        var samples = 0
        var last: UInt64 = 0
        var increases = 0
        var longest = 0
        var pressure = 0

        mutating func add(_ bytes: UInt64) {
            increases = samples > 0 && bytes > last ? increases + 1 : 0
            longest = max(longest, increases)
            peak = max(peak, bytes)
            last = bytes
            samples += 1
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: Samples())
    private let queue = DispatchQueue(label: "eyelevel.memory")
    private let timer: DispatchSourceTimer
    private let pressure: DispatchSourceMemoryPressure
    private let initialSwap = swap()

    init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
        pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        pressure.setEventHandler { [state] in state.withLock { $0.pressure += 1 } }
        timer.setEventHandler { [state] in
            if let bytes = ProcessMemory.footprint { state.withLock { $0.add(bytes) } }
        }
        timer.schedule(deadline: .now(), repeating: 1)
        timer.resume()
        pressure.resume()
    }

    private static func swap() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    func finish() -> Samples {
        timer.cancel()
        pressure.cancel()
        queue.sync {}
        if let bytes = ProcessMemory.footprint { state.withLock { $0.add(bytes) } }
        let result = state.withLock { $0 }
        let change = Self.swap().flatMap { end in initialSwap.map { String(Int64(end) - Int64($0)) } } ?? "unavailable"
        print(
            "footprint samples \(result.samples), sampled peak/last bytes \(result.peak)/\(result.last), longest consecutive increases \(result.longest), pressure events \(result.pressure), system swap change bytes \(change)"
        )
        return result
    }
}
