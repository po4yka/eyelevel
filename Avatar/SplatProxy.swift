import Foundation
import Metal
import QuartzCore
import simd

/// A proxy of the avatar render of candidate C: Gaussians with no meaning, sorted for each frame and drawn from far to near into an image of the crop. Only the times are results.
/// shortcut: the color has no dependence on the view direction, add spherical harmonics when the class of the personal 3D model is selected.
final class SplatProxy {
    /// Seconds for one frame.
    struct Times {
        var sort: Double
        var encode: Double
        var gpu: Double
        var total: Double
    }

    private struct Splat {
        var center: SIMD4<Float>
        var covA: SIMD4<Float>
        var covB: SIMD4<Float>
        var color: SIMD4<Float>
    }

    private struct Uniforms {
        var view: simd_float4x4
        var focal: SIMD2<Float>
        var viewport: SIMD2<Float>
    }

    /// A fixed sequence, so that each run has the same model.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The distance from the camera to the center of the model. The model has a half width of 1 and fills the width of the image.
    private static let distance: Float = 4

    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let countPipeline: MTLRenderPipelineState
    private let splats: MTLBuffer
    private let order: MTLBuffer
    private let target: MTLTexture
    private let countTarget: MTLTexture
    private let centers: [SIMD3<Float>]
    private let size: SIMD2<Float>

    /// `spread` is the standard deviation of a Gaussian relative to the side of the square that one Gaussian has when the Gaussians share the image equally.
    init(device: MTLDevice, count: Int, width: Int, height: Int, spread: Float) throws {
        guard let commandQueue = device.makeCommandQueue() else { throw RenderError.metal("no command queue") }
        self.commandQueue = commandQueue
        size = SIMD2(Float(width), Float(height))

        let library = try device.makeDefaultLibrary(bundle: Bundle(for: SplatProxy.self))
        func pipeline(_ fragment: String, _ format: MTLPixelFormat, source: MTLBlendFactor, destination: MTLBlendFactor)
            throws -> MTLRenderPipelineState
        {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "splatVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let attachment = descriptor.colorAttachments[0]
            attachment?.pixelFormat = format
            attachment?.isBlendingEnabled = true
            attachment?.sourceRGBBlendFactor = source
            attachment?.sourceAlphaBlendFactor = source
            attachment?.destinationRGBBlendFactor = destination
            attachment?.destinationAlphaBlendFactor = destination
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        self.pipeline = try pipeline("splatFragment", .rgba16Float, source: .one, destination: .oneMinusSourceAlpha)
        countPipeline = try pipeline("splatCount", .r32Float, source: .one, destination: .one)

        target = try Self.texture(device, .rgba16Float, width: width, height: height)
        countTarget = try Self.texture(device, .r32Float, width: width, height: height)

        let (centers, values) = Self.model(count: count, width: width, height: height, spread: spread)
        self.centers = centers
        guard
            let splats = device.makeBuffer(bytes: values, length: count * MemoryLayout<Splat>.stride),
            let order = device.makeBuffer(length: count * MemoryLayout<UInt32>.stride)
        else { throw RenderError.metal("no splat buffer") }
        self.splats = splats
        self.order = order
    }

    private static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, width: Int, height: Int) throws
        -> MTLTexture
    {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RenderError.metal("no splat target")
        }
        return texture
    }

    /// The centers and the Gaussians of the model, from the fixed sequence.
    private static func model(count: Int, width: Int, height: Int, spread: Float) -> ([SIMD3<Float>], [Splat]) {
        var generator = Generator()
        func random(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &generator) }
        // One pixel at the distance of the model is 2 / width, because the half width of the model is 1.
        let sigma = spread * (Float(width * height) / Float(count)).squareRoot() * 2 / Float(width)
        let half = SIMD3<Float>(1, Float(height) / Float(width), 0.1)
        var centers: [SIMD3<Float>] = []
        var values: [Splat] = []
        centers.reserveCapacity(count)
        values.reserveCapacity(count)
        for _ in 0..<count {
            let center = SIMD3(random(-1...1), random(-1...1), random(-1...1)) * half
            let scale = sigma * SIMD3(random(0.5...2), random(0.5...2), 0.2)
            let axis = SIMD4(random(-1...1), random(-1...1), random(-1...1), random(0.1...1))
            let rotation = simd_float3x3(simd_quatf(vector: simd_normalize(axis)))
            let covariance = rotation * simd_float3x3(diagonal: scale * scale) * rotation.transpose
            centers.append(center)
            values.append(
                Splat(
                    center: SIMD4(center, random(0.2...0.9)),
                    covA: SIMD4(covariance[0], 0),
                    covB: SIMD4(covariance[1][1], covariance[1][2], covariance[2][2], 0),
                    color: SIMD4(random(0...1), random(0...1), random(0...1), 1)))
        }
        return (centers, values)
    }

    /// Sorts the Gaussians for a model that is turned by `angle` radians around its vertical axis, draws them, and waits for the GPU.
    func render(angle: Float) throws -> Times {
        let start = CACurrentMediaTime()
        var uniforms = sort(angle: angle)
        let sorted = CACurrentMediaTime()
        let commands = try draw(pipeline, into: target, uniforms: &uniforms)
        commands.commit()
        let encoded = CACurrentMediaTime()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.metal(error.localizedDescription) }
        return Times(
            sort: sorted - start, encode: encoded - sorted, gpu: commands.gpuEndTime - commands.gpuStartTime,
            total: CACurrentMediaTime() - start)
    }

    /// The mean number of quads that cover one pixel of the image, at `angle`.
    func overdraw(angle: Float) throws -> Double {
        var uniforms = sort(angle: angle)
        let commands = try draw(countPipeline, into: countTarget, uniforms: &uniforms)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.metal(error.localizedDescription) }
        var counts = [Float](repeating: 0, count: countTarget.width * countTarget.height)
        countTarget.getBytes(
            &counts, bytesPerRow: countTarget.width * MemoryLayout<Float>.stride,
            from: MTLRegionMake2D(0, 0, countTarget.width, countTarget.height), mipmapLevel: 0)
        return counts.reduce(0) { $0 + Double($1) } / Double(counts.count)
    }

    /// Writes the draw order for the angle and gives the uniforms of the view.
    private func sort(angle: Float) -> Uniforms {
        let rotation = simd_float3x3(simd_quatf(angle: angle, axis: SIMD3(0, 1, 0)))
        // The depth of a center is the z row of the rotation times the center, plus the distance.
        let row = rotation.transpose[2]
        let indices = SplatOrder.farToNear(centers.map { simd_dot(row, $0) })
        order.contents().copyMemory(from: indices, byteCount: indices.count * MemoryLayout<UInt32>.stride)
        var view = simd_float4x4(
            SIMD4(rotation[0], 0), SIMD4(rotation[1], 0), SIMD4(rotation[2], 0), SIMD4(0, 0, Self.distance, 1))
        view[3].w = 1
        let focal = size.x * Self.distance / 2
        return Uniforms(view: view, focal: SIMD2(focal, focal), viewport: size)
    }

    private func draw(_ pipeline: MTLRenderPipelineState, into texture: MTLTexture, uniforms: inout Uniforms) throws
        -> MTLCommandBuffer
    {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let commands = commandQueue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { throw RenderError.metal("no splat encoder") }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(splats, offset: 0, index: 0)
        encoder.setVertexBuffer(order, offset: 0, index: 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: centers.count)
        encoder.endEncoding()
        return commands
    }
}
