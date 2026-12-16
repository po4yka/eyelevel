import CoreGraphics
import MetalKit
import simd

/// Offline renderer. The player actor owns the queue and waits for each result.
final class NormalizedCrop {
    private let loader: MTKTextureLoader
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let function = try device.makeDefaultLibrary(bundle: Bundle(for: NormalizedCrop.self))
                .makeFunction(name: "normalizeRegion")
        else { throw RenderError.metal("Cannot load the normalization kernel.") }
        pipeline = try device.makeComputePipelineState(function: function)
        self.queue = queue
        loader = MTKTextureLoader(device: device)
    }

    private func parameters(_ warp: Normalization) -> [SIMD4<Float>] {
        let columns = warp.rotation.transpose.columns
        let lens = warp.camera
        let center = warp.region.center
        return [
            SIMD4(columns.0, 0), SIMD4(columns.1, 0), SIMD4(columns.2, 0),
            SIMD4(center.x, center.y, warp.focal, 0),
            SIMD4(lens.cx, lens.cy, lens.fx, lens.fy),
            SIMD4(lens.k1, lens.k2, lens.k3, 0), SIMD4(lens.p2, lens.p1, 0, 0),
        ].map { SIMD4<Float>($0) }
    }

    func render(_ frame: CGImage, warp: Normalization) throws -> (image: CGImage, coverage: Double) {
        try warp.camera.validate(width: frame.width, height: frame.height)
        let input = try loader.newTexture(
            cgImage: frame, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
        let width = warp.region.width
        let height = warp.region.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderWrite
        descriptor.storageMode = .shared
        guard let output = queue.device.makeTexture(descriptor: descriptor),
            let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder()
        else { throw RenderError.metal("Cannot allocate the normalization pass.") }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        let values = parameters(warp)
        encoder.setBytes(values, length: values.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw RenderError.metal("Normalization failed.") }
        return try Self.read(output)
    }

    private static func read(_ texture: MTLTexture) throws -> (CGImage, Double) {
        let width = texture.width
        let height = texture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var valid = 0
        for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] == 255 { valid += 1 }
        guard valid > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw GeometryFailure.outside }
        return (image, Double(valid) / Double(width * height))
    }
}
