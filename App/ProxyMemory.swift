import CoreML
import Metal

/// Run the two frame-path models in a fresh process. The process also pays for the runtime and textures.
enum ProxyMemory {
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count == 2,
            let unit = InferenceMeasurement.units.first(where: { $0.0 == arguments[1] })
        else {
            print("usage: --measure-proxy-memory <compiled directory> <compute units>")
            exit(2)
        }
        do {
            guard let device = MTLCreateSystemDefaultDevice(), let baseline = ProcessMemory.footprint else {
                throw LocalFailure("Cannot read the initial footprint or open Metal.")
            }
            let stage = try ProxyStage(directory: URL(fileURLWithPath: arguments[0]), units: unit.1, device: device)
            let width = stage.crop.width
            let height = stage.crop.height
            let zeros = [Float16](repeating: 0, count: width * height * 4)
            stage.crop.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: zeros, bytesPerRow: width * 8)
            if unit.1 == .cpuAndGPU { try stage.warmUpGenerator(profile: nil) }
            var samples = MemorySampler.Samples()
            for _ in 0..<300 {
                _ = try autoreleasepool { try stage.run() }
                guard let bytes = ProcessMemory.footprint else { throw LocalFailure("No process footprint.") }
                samples.add(bytes)
            }
            print(
                "isolated proxies \(unit.0), \(samples.samples) pairs, bytes baseline/peak/last \(baseline)/\(samples.peak)/\(samples.last)"
            )
            print(
                "sampled peak increase including runtime and textures, bytes \(Int64(samples.peak) - Int64(baseline))")
            exit(0)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}
