import CoreML
import Foundation

/// Measures the calls of the proxy graphs at the frame rate: one estimator call, one generator call, and one call of the dispatch proxy for each frame.
/// The models have no weights with a meaning, so only the times are results.
enum InferenceMeasurement {
    private static let frameInterval = 1.0 / 30
    /// Seconds before the window starts. Frames of this time are not in the statistics.
    private static let warmUp = 5.0
    static let units: [(String, MLComputeUnits)] = [
        ("cpuOnly", .cpuOnly), ("cpuAndGPU", .cpuAndGPU), ("cpuAndNeuralEngine", .cpuAndNeuralEngine), ("all", .all),
    ]

    static func run(arguments: [String]) -> Never {
        guard arguments.count >= 2, let seconds = BenchmarkDuration.seconds(arguments[1]) else {
            print("usage: --measure-inference <directory of the compiled proxy models> <seconds for each compute unit>")
            exit(2)
        }
        let directory = URL(fileURLWithPath: arguments[0], isDirectory: true)
        do {
            print(
                "MEASURED \(Date().ISO8601Format()), proxy graphs, \(seconds) s for each compute unit after \(warmUp) s"
            )
            print(Conditions.fixed)
            for (name, unit) in units {
                print(try measure(name, unit, directory: directory, seconds: seconds))
            }
            exit(0)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func measure(_ name: String, _ unit: MLComputeUnits, directory: URL, seconds: Double) throws
        -> String
    {
        let loadStart = hostSeconds()
        var frame = try ProxyFrame(directory: directory, unit: unit)
        let loaded = hostSeconds()
        let start = Conditions().text
        var times: [ProxyFrame.Times] = []
        var late = 0
        let windowStart = loaded + warmUp
        var deadline = loaded
        while deadline < windowStart + seconds {
            // The calls start at the frame rate, as in a call. A frame that is not complete at the next start is late.
            Thread.sleep(forTimeInterval: max(0, deadline - hostSeconds()))
            let result = try frame.run()
            if deadline >= windowStart {
                times.append(result)
                if result.timing.late(deadline: deadline + frameInterval) { late += 1 }
            }
            // A camera gives its frames at fixed times. After a late frame the next start is the next of those times, not a series of calls without a pause.
            repeat { deadline += frameInterval } while deadline < hostSeconds()
        }
        try BenchmarkDuration.requireSamples(times.count)
        return [
            "compute units \(name): load of three models \(String(format: "%.2f", loaded - loadStart)) s, frames \(times.count), late frames \(late)",
            "  start: \(start)",
            "  end: \(Conditions().text)",
            "  call, ms: p50 / p95 / max",
            line("estimator", times.map(\.estimator)),
            line("generator", times.map(\.generator)),
            line("estimator and generator, two calls", times.map { $0.estimator + $0.generator }),
            line("dispatch proxy, one call with the tensors of the generator", times.map(\.dispatch)),
            line("output validation", times.map(\.timing.validation)),
        ].joined(separator: "\n")
    }

    private static func line(_ name: String, _ seconds: [Double]) -> String {
        guard let p50 = FrameStatistics.percentile(seconds, 0.5), let p95 = FrameStatistics.percentile(seconds, 0.95),
            let max = seconds.max()
        else { return "  \(name): no frames" }
        return String(format: "  %@: %.2f / %.2f / %.2f", name, p50 * 1000, p95 * 1000, max * 1000)
    }
}

/// The three proxy models and the tensors of one frame.
private struct ProxyFrame {
    struct Times {
        let estimator: Double
        let generator: Double
        let dispatch: Double
        let timing: ProxyTiming
    }

    private let estimator: MLModel
    private let generator: MLModel
    private let dispatch: MLModel
    private let source: MLMultiArray
    private let mask: MLMultiArray
    private let control: MLMultiArray
    private var state: MLMultiArray

    init(directory: URL, unit: MLComputeUnits) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = unit
        func load(_ name: String) throws -> MLModel {
            try MLModel(contentsOf: directory.appendingPathComponent("\(name).mlmodelc"), configuration: configuration)
        }
        estimator = try load("proxy_estimator")
        generator = try load("proxy_generator")
        dispatch = try load("proxy_dispatch")
        source = try proxyTensor([1, 3, 128, 256])
        mask = try proxyTensor([1, 1, 128, 256])
        control = try proxyTensor([1, 32, 1, 1])
        state = try proxyTensor([1, 16, 16, 32])
    }

    /// One estimator call, one generator call, and one call of the dispatch proxy. The state of the generator goes to its next call.
    mutating func run() throws -> Times {
        let start = hostSeconds()
        _ = try estimator.prediction(from: MLDictionaryFeatureProvider(dictionary: ["source_rgb": source]))
        let estimated = hostSeconds()
        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "source_rgb": source, "input_mask": mask, "control": control, "state_in": state,
        ])
        let generated = try generator.prediction(from: inputs)
        let done = hostSeconds()
        let dispatchedOutput = try dispatch.prediction(from: inputs)
        let dispatched = hostSeconds()
        _ = try ProxyContract(dispatchedOutput)
        state = try ProxyContract(generated).state
        return Times(
            estimator: estimated - start, generator: done - estimated, dispatch: dispatched - done,
            timing: ProxyTiming(completed: dispatched, validated: hostSeconds()))
    }
}

/// Fixed values in the range of the contract. The values have no meaning.
func proxyTensor(_ shape: [Int]) throws -> MLMultiArray {
    let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
    array.withUnsafeMutableBufferPointer(ofType: Float16.self) { values, _ in
        for index in values.indices { values[index] = Float16(index % 7) / 7 - 0.5 }
    }
    return array
}
