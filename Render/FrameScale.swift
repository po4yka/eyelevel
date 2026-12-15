import CoreVideo
import Metal

/// Keep both views of the same frame until the final bypass decision.
struct PublicationBuffers {
    let source: CVPixelBuffer
    let composite: CVPixelBuffer

    func select(bypass: Bool) -> CVPixelBuffer { bypass ? source : composite }
}

extension FrameRenderer {
    /// Encode the source and, when correction is active, the full-resolution composite.
    func downscale(
        source: CVPixelBuffer, composite: CVPixelBuffer, into outputs: PublicationBuffers,
        completion: @escaping @Sendable (Result<Double, Error>) -> Void
    ) throws {
        guard let commands = commandQueue.makeCommandBuffer(),
            (source === composite) == (outputs.source === outputs.composite)
        else { throw RenderError.metal("invalid scale request") }
        var textures = try scale(source, to: outputs.source, commands: commands)
        if source !== composite {
            textures += try scale(composite, to: outputs.composite, commands: commands)
        }
        commit(commands, keepAlive: [source, composite, outputs, textures], completion: completion)
    }

    private func scale(_ input: CVPixelBuffer, to output: CVPixelBuffer, commands: MTLCommandBuffer) throws
        -> [CVMetalTexture]
    {
        guard CaptureSize.fullHD.accepts(input), CaptureSize.hd.accepts(output) else {
            throw RenderError.metal("unexpected scale dimensions or pixel format")
        }
        FrameColor.copyAttachments(from: input, to: output)
        // The clean aperture of the large input is invalid in the smaller image.
        CVBufferRemoveAttachment(output, kCVImageBufferCleanApertureKey)
        var textures: [CVMetalTexture] = []
        for plane in 0...1 {
            let format: MTLPixelFormat = plane == 0 ? .r8Unorm : .rg8Unorm
            let read = try texture(input, plane: plane, format: format, usage: .shaderRead)
            let write = try texture(output, plane: plane, format: format, usage: .renderTarget)
            textures += [read, write]
            guard let source = CVMetalTextureGetTexture(read), let target = CVMetalTextureGetTexture(write) else {
                throw RenderError.metal("no scale texture")
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
                throw RenderError.metal("no scale encoder")
            }
            var size = SIMD2<Float>(Float(target.width), Float(target.height))
            encoder.setRenderPipelineState(scalePipelines[plane])
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentBytes(&size, length: MemoryLayout.size(ofValue: size), index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        return textures
    }
}
