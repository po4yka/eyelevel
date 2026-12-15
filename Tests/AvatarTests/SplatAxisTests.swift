import Metal
import Testing
import simd

struct SplatAxisTests {
    @Test("The principal axis follows the larger projected variance")
    func diagonal() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeDefaultLibrary(bundle: Bundle(for: SplatProxy.self))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "splatVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "splatCount")
        descriptor.colorAttachments[0].pixelFormat = .r32Float
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        for xVariance: Float in [1, 9] {
            let pixels = try draw(device, pipeline, xVariance)
            // The center is (16, 16). A distance of six pixels is inside only on the major axis.
            #expect((pixels[16 * 32 + 22] == 1) == (xVariance == 9))
            #expect((pixels[22 * 32 + 16] == 1) == (xVariance == 1))
        }
    }

    private func draw(_ device: MTLDevice, _ pipeline: MTLRenderPipelineState, _ xVariance: Float) throws -> [Float] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: 32, height: 32, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let queue = try #require(device.makeCommandQueue())
        let commands = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline)
        var splat = [SIMD4<Float>(0, 0, 1, 1), SIMD4(xVariance, 0, 0, 0), SIMD4(10 - xVariance, 0, 1, 0), .zero]
        var order: UInt32 = 0
        var uniforms = (matrix_identity_float4x4, SIMD4<Float>(1, 1, 32, 32))
        encoder.setVertexBytes(&splat, length: 4 * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setVertexBytes(&order, length: MemoryLayout<UInt32>.stride, index: 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        var pixels = [Float](repeating: 0, count: 32 * 32)
        texture.getBytes(
            &pixels, bytesPerRow: 32 * MemoryLayout<Float>.stride,
            from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
        return pixels
    }
}
