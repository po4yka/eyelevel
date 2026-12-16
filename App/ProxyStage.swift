import CoreML
import Metal

/// Runs the proxy estimator and the proxy generator on the crop of one frame (docs/specs/proxy-graphs.md).
/// The scheduler has one active frame, so one frame uses the textures and the tensors at a time.
/// shortcut: the state is not reset at an epoch change and has no revision, add the rules of ARCHITECTURE.md section 8.5 with the first trained generator.
final class ProxyStage: @unchecked Sendable {
    typealias Times = ProxyTimes

    /// The renderer writes the crop here.
    let crop: MTLTexture
    /// The image that the composite reads.
    let generated: MTLTexture

    private let estimator: MLModel
    private let generator: MLModel
    private let source: MLMultiArray
    private let mask: MLMultiArray
    private let control: MLMultiArray
    private var state: MLMultiArray
    private var pixels: [Float16]
    private let region = MTLRegionMake2D(0, 0, FrameRenderer.cropWidth, FrameRenderer.cropHeight)
    private let bytesPerRow = FrameRenderer.cropWidth * 4 * MemoryLayout<Float16>.stride

    init(directory: URL, units: MLComputeUnits, device: MTLDevice) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        func load(_ name: String) throws -> MLModel {
            try MLModel(contentsOf: directory.appendingPathComponent("\(name).mlmodelc"), configuration: configuration)
        }
        estimator = try load("proxy_estimator")
        generator = try load("proxy_generator")
        let (width, height) = (FrameRenderer.cropWidth, FrameRenderer.cropHeight)
        source = try proxyTensor([1, 3, height, width])
        mask = try proxyTensor([1, 1, height, width])
        control = try proxyTensor([1, 32, 1, 1])
        state = try proxyTensor([1, 16, 16, 32])
        pixels = [Float16](repeating: 0, count: width * height * 4)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: FrameRenderer.generatedPixelFormat, width: width, height: height, mipmapped: false)
        // The CPU reads the crop and writes the generated image.
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let crop = device.makeTexture(descriptor: descriptor)
        descriptor.usage = .shaderRead
        guard let crop, let generated = device.makeTexture(descriptor: descriptor)
        else { throw RenderError.metal("no proxy texture") }
        (self.crop, self.generated) = (crop, generated)
    }

    private func predictGenerator() throws -> MLFeatureProvider {
        try generator.prediction(
            from: MLDictionaryFeatureProvider(dictionary: [
                "source_rgb": source, "input_mask": mask, "control": control, "state_in": state,
            ]))
    }

    /// Use the initial tensors before the first crop. Only run() can advance the temporal state.
    func warmUpGenerator(profile: Timings?) throws {
        let start = hostSeconds()
        let output = try predictGenerator()
        let completed = hostSeconds()
        _ = try ProxyContract(output)
        profile?.record([("startup generator", completed - start), ("startup validation", hostSeconds() - completed)])
    }

    /// Call after the GPU wrote `crop`. After the return, `generated` has the output of the proxy generator.
    func run() throws -> Times {
        let start = hostSeconds()
        let count = FrameRenderer.cropWidth * FrameRenderer.cropHeight
        crop.getBytes(&pixels, bytesPerRow: bytesPerRow, from: region, mipmapLevel: 0)
        // Interleaved RGBA in [0,1] to planar RGB in [-1,1].
        pixels.withUnsafeBufferPointer { pixels in
            source.withUnsafeMutableBufferPointer(ofType: Float16.self) { planes, _ in
                for index in 0..<count {
                    for channel in 0..<3 { planes[channel * count + index] = pixels[index * 4 + channel] * 2 - 1 }
                }
            }
        }
        let copied = hostSeconds()
        let estimate = try estimator.prediction(from: MLDictionaryFeatureProvider(dictionary: ["source_rgb": source]))
        let estimated = hostSeconds()
        let output = try predictGenerator()
        let generatedAt = hostSeconds()
        try ProxyContract.checkEstimator(estimate)
        let validated = try ProxyContract(output)
        state = validated.state
        let timing = ProxyTiming(completed: generatedAt, validated: hostSeconds())
        pixels.withUnsafeMutableBufferPointer { pixels in
            validated.image.withUnsafeBufferPointer(ofType: Float16.self) { planes in
                for index in 0..<count {
                    for channel in 0..<3 { pixels[index * 4 + channel] = planes[channel * count + index] * 0.5 + 0.5 }
                    pixels[index * 4 + 3] = 1
                }
            }
        }
        generated.replace(region: region, mipmapLevel: 0, withBytes: pixels, bytesPerRow: bytesPerRow)
        return Times(
            copies: timing.copies(inputSeconds: copied - start, outputFinished: hostSeconds()),
            estimator: estimated - copied,
            generator: generatedAt - estimated, validation: timing.validation)
    }
}
