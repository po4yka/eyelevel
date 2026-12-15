import Foundation
import Metal

/// Measures the proxy of the avatar render of candidate C at the frame rate, for a set of model sizes. The Gaussians have no meaning, so only the times are results.
enum AvatarMeasurement {
    private static let frameInterval = 1.0 / 30
    /// Seconds before the window starts. Frames of this time are not in the statistics.
    private static let warmUp = 1.0
    private static let counts = [25_000, 50_000, 100_000, 200_000, 400_000]
    private static let sizes = [(FrameRenderer.cropWidth, FrameRenderer.cropHeight), (512, 256)]
    private static let spreads: [Float] = [0.5, 1]

    static func run(seconds text: String) -> Never {
        guard let seconds = BenchmarkDuration.seconds(text) else {
            print("usage: --measure-avatar <seconds for each configuration>")
            exit(2)
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("FAIL: no Metal device")
            exit(1)
        }
        print("MEASURED \(Date().ISO8601Format()), avatar proxy, \(seconds) s for each configuration after \(warmUp) s")
        print(Conditions.fixed)
        print("start: \(Conditions().text)")
        do {
            for (width, height) in sizes {
                for spread in spreads {
                    for count in counts {
                        let proxy = try SplatProxy(
                            device: device, count: count, width: width, height: height, spread: spread)
                        let label = "\(count) Gaussians, \(width)x\(height), spread \(spread)"
                        print("\(label): \(try measure(proxy, seconds: seconds))")
                    }
                }
            }
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        print("end: \(Conditions().text)")
        exit(0)
    }

    private static func measure(_ proxy: SplatProxy, seconds: Double) throws -> String {
        let overdraw = try proxy.overdraw(angle: 0)
        var times: [SplatProxy.Times] = []
        var late = 0
        let windowStart = hostSeconds() + warmUp
        var deadline = hostSeconds()
        while deadline < windowStart + seconds {
            Thread.sleep(forTimeInterval: max(0, deadline - hostSeconds()))
            // The model turns as a head does in a call, so that the order changes between frames.
            let frame = try proxy.render(angle: 0.2 * Float(sin(deadline)))
            if deadline >= windowStart {
                if hostSeconds() > deadline + frameInterval { late += 1 }
                times.append(frame)
            }
            repeat { deadline += frameInterval } while deadline < hostSeconds()
        }
        try BenchmarkDuration.requireSamples(times.count)
        func stage(_ name: String, _ value: (SplatProxy.Times) -> Double) -> String {
            let values = times.map { value($0) * 1000 }
            let p50 = FrameStatistics.percentile(values, 0.5) ?? .nan
            let p95 = FrameStatistics.percentile(values, 0.95) ?? .nan
            return "\(name) \(String(format: "%.2f / %.2f", p50, p95))"
        }
        return [
            String(format: "%.1f quads on a pixel", overdraw), "\(times.count) frames", "late \(late)",
            "ms p50 / p95", stage("sort", \.sort), stage("encode", \.encode), stage("GPU", \.gpu),
            stage("total", \.total),
        ].joined(separator: ", ")
    }
}
