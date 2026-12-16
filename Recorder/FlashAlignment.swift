import CoreMedia
import Foundation

/// The first bright sample after a dark interval marks one edge. Require two complete pulses.
struct FlashDetector {
    struct Pair {
        let first: Double
        let last: Double
        func relative(to other: Pair) -> (offset: Double, drift: Double) {
            (first - other.first, (last - first) - (other.last - other.first))
        }
    }
    private var edges: [Double] = []
    private var previous: Double?
    private var baseline: Double?
    private var bright = false
    private var highSamples = 0

    mutating func add(time: Double, mean: Double) throws {
        guard time.isFinite, mean.isFinite, (0...255).contains(mean), previous.map({ time > $0 }) ?? true else {
            throw RecorderError.incomplete("Invalid flash timeline.")
        }
        previous = time
        guard let base = baseline else {
            baseline = mean
            return
        }
        if bright {
            if mean < base + 20 {
                guard highSamples >= 2 else { throw RecorderError.incomplete("Isolated bright frame.") }
                bright = false
            } else {
                highSamples += 1
            }
        } else if mean > base + 40 {
            guard edges.count < 2 else { throw RecorderError.incomplete("Extra flash.") }
            edges.append(time)
            bright = true
            highSamples = 1
        } else {
            baseline = 0.9 * base + 0.1 * mean
        }
    }

    func finish() throws -> Pair {
        guard edges.count == 2, !bright else { throw RecorderError.incomplete("Missing or incomplete flashes.") }
        return Pair(first: edges[0], last: edges[1])
    }

    static func analyze(_ directory: URL) throws -> [Pair] {
        var detectors = Array(repeating: FlashDetector(), count: StreamGroup.names.count)
        try StreamGroup.verify(directory) { index, frame, planes in
            guard frame.pixelFormat == VirtualCamera.pixelFormat else {
                throw RecorderError.unsupportedPixelFormat(frame.pixelFormat)
            }
            let y = planes[0]
            var total = 0
            var count = 0
            for i in stride(from: 0, to: y.count, by: 127) {
                total += Int(y[i])
                count += 1
            }
            let time = CMTime(value: frame.presentationValue, timescale: frame.presentationTimescale)
            try detectors[index].add(time: time.seconds, mean: Double(total) / Double(count))
        }
        return try detectors.map { try $0.finish() }
    }
}
