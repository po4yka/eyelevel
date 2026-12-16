import CoreVideo
import Foundation
import Metal

/// The composite bounding box in the frame, in luma pixels. All values are even, so that the box holds complete 2 x 2 chroma blocks.
struct RenderBox: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

enum RenderError: LocalizedError {
    case metal(String)
    case unsupportedColor(String)
    case invalidBox

    var errorDescription: String? {
        switch self {
        case .metal(let message): "Metal: \(message)"
        case .unsupportedColor(let message): "The color of the frame is not supported: \(message)"
        case .invalidBox: "The composite bounding box is not even or is not inside the frame."
        }
    }
}

/// The color of a frame, read from its attachments. There is no default: a frame without the attachments is not rendered.
struct FrameColor: Equatable {
    var kr: Float
    var kb: Float
    /// 0: Rec. 709. 1: sRGB. The values agree with `Shaders.metal`.
    var transfer: Int32

    /// Keep the color that the renderer reads even when the source marks it as local.
    static func copyAttachments(from source: CVPixelBuffer, to output: CVPixelBuffer) {
        CVBufferRemoveAllAttachments(output)
        if let attachments = CVBufferCopyAttachments(source, .shouldPropagate) {
            CVBufferSetAttachments(output, attachments, .shouldPropagate)
        }
        for key in [kCVImageBufferYCbCrMatrixKey, kCVImageBufferTransferFunctionKey, kCVImageBufferColorPrimariesKey] {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(output, key, value, .shouldPropagate)
            }
        }
    }

    init(buffer: CVPixelBuffer) throws {
        func attachment(_ key: CFString) -> String? {
            CVBufferCopyAttachment(buffer, key, nil) as? String
        }
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey)
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String {
            (kr, kb) = (0.2126, 0.0722)
        } else if matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String {
            (kr, kb) = (0.299, 0.114)
        } else {
            throw RenderError.unsupportedColor("matrix \(matrix ?? "absent")")
        }
        let function = attachment(kCVImageBufferTransferFunctionKey)
        if function == kCVImageBufferTransferFunction_ITU_R_709_2 as String {
            transfer = 0
        } else if function == kCVImageBufferTransferFunction_sRGB as String {
            transfer = 1
        } else {
            throw RenderError.unsupportedColor("transfer function \(function ?? "absent")")
        }
        // The model works with sRGB primaries, which are the Rec. 709 primaries. A wider gamut needs a conversion that is not built.
        guard attachment(kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_709_2 as String else {
            throw RenderError.unsupportedColor("primaries \(attachment(kCVImageBufferColorPrimariesKey) ?? "absent")")
        }
    }
}

/// Crop with color conversion, and composite in YCbCr 4:2:0, for one frame (ARCHITECTURE.md sections 4.1 and 4.2).
/// The planes outside the box are copied without conversion. Inside the box only the change of the blend is added to the source values.
/// shortcut: the crop is the box at scale 1 with no rotation, replace with the normalized crop transform when `Geometry/` exists.
final class FrameRenderer: @unchecked Sendable {
    /// The crop size of the model contract draft (ARCHITECTURE.md section 8.2). The input size is an open decision.
    static let cropWidth = 256
    static let cropHeight = 128
    static let generatedPixelFormat = MTLPixelFormat.rgba16Float

    let device: MTLDevice
    let profile: Timings?
    let commandQueue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    let scalePipelines: [MTLRenderPipelineState]
    private let cropPipeline: MTLRenderPipelineState
    private let lumaPipeline: MTLRenderPipelineState
    private let chromaPipeline: MTLRenderPipelineState
    private let cropTexture: MTLTexture

    private struct Uniforms {
        var boxOrigin: SIMD2<Float>
        var boxSize: SIMD2<Float>
        var kr: Float
        var kb: Float
        var transfer: Int32
        var feather: Float

        init(box: RenderBox, color: FrameColor) {
            boxOrigin = SIMD2(Float(box.x), Float(box.y))
            boxSize = SIMD2(Float(box.width), Float(box.height))
            (kr, kb, transfer, feather) = (color.kr, color.kb, color.transfer, 16)
        }
    }

    init(profile: Timings? = nil) throws {
        self.profile = profile
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue() else {
            throw RenderError.metal("no device")
        }
        self.device = device
        self.commandQueue = commandQueue

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { throw RenderError.metal("no texture cache") }
        textureCache = cache

        let library = try device.makeDefaultLibrary(bundle: Bundle(for: FrameRenderer.self))
        func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "fullscreenVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        scalePipelines = try [pipeline("scalePlane", .r8Unorm), pipeline("scalePlane", .rg8Unorm)]
        cropPipeline = try pipeline("cropFragment", Self.generatedPixelFormat)
        lumaPipeline = try pipeline("lumaFragment", .r8Unorm)
        chromaPipeline = try pipeline("chromaFragment", .rg8Unorm)

        let cropDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.generatedPixelFormat, width: Self.cropWidth, height: Self.cropHeight, mipmapped: false)
        cropDescriptor.usage = [.renderTarget, .shaderRead]
        cropDescriptor.storageMode = .private
        guard let cropTexture = device.makeTexture(descriptor: cropDescriptor) else {
            throw RenderError.metal("no crop texture")
        }
        self.cropTexture = cropTexture
    }

    /// Writes `output` from `source`. `generated` is the sRGB image for the box, in `generatedPixelFormat`. Without it the crop of the source is the generated image, and the output is the source with rounding in the box.
    /// `completion` runs on a Metal thread after the GPU wrote the output, with the GPU time in seconds.
    func render(
        source: CVPixelBuffer,
        output: CVPixelBuffer,
        box: RenderBox,
        generated: MTLTexture? = nil,
        completion: @escaping @Sendable (Result<Double, Error>) -> Void
    ) throws {
        let color = try validate(source: source, output: output, box: box, generated: generated)

        let sourceLuma = try texture(source, plane: 0, format: .r8Unorm, usage: .shaderRead)
        let sourceChroma = try texture(source, plane: 1, format: .rg8Unorm, usage: .shaderRead)
        let outputLuma = try texture(output, plane: 0, format: .r8Unorm, usage: .renderTarget)
        let outputChroma = try texture(output, plane: 1, format: .rg8Unorm, usage: .renderTarget)
        guard let luma = CVMetalTextureGetTexture(sourceLuma), let chroma = CVMetalTextureGetTexture(sourceChroma),
            let targetLuma = CVMetalTextureGetTexture(outputLuma),
            let targetChroma = CVMetalTextureGetTexture(outputChroma),
            let commands = commandQueue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.metal("no texture or command buffer") }

        // Outside the box: a copy of the planes without conversion.
        blit.copy(from: luma, to: targetLuma)
        blit.copy(from: chroma, to: targetChroma)
        blit.endEncoding()

        func viewport(scale: Int) -> MTLViewport {
            MTLViewport(
                originX: Double(box.x / scale), originY: Double(box.y / scale), width: Double(box.width / scale),
                height: Double(box.height / scale), znear: 0, zfar: 1)
        }
        var pass = DrawPass(commands: commands, luma: luma, chroma: chroma, uniforms: Uniforms(box: box, color: color))
        // The crop of the source is the generated image only when the caller gives none.
        if generated == nil { try draw(&pass, cropPipeline, to: cropTexture, viewport: nil, generated: nil) }
        let image = generated ?? cropTexture
        try draw(&pass, lumaPipeline, to: targetLuma, viewport: viewport(scale: 1), generated: image)
        try draw(&pass, chromaPipeline, to: targetChroma, viewport: viewport(scale: 2), generated: image)

        // The buffers and their textures must live until the GPU completes.
        nonisolated(unsafe) let keepAlive: [Any] = [
            source, output, sourceLuma, sourceChroma, outputLuma, outputChroma, image,
        ]
        commit(commands, keepAlive: keepAlive, completion: completion)
    }

    /// Writes the crop of `source` into `target`, for a generator that runs between the crop and the composite.
    /// `completion` runs on a Metal thread after the GPU wrote `target`, with the GPU time in seconds.
    func crop(
        source: CVPixelBuffer, box: RenderBox, into target: MTLTexture,
        completion: @escaping @Sendable (Result<Double, Error>) -> Void
    ) throws {
        let color = try validate(source: source, output: source, box: box, generated: target)
        let sourceLuma = try texture(source, plane: 0, format: .r8Unorm, usage: .shaderRead)
        let sourceChroma = try texture(source, plane: 1, format: .rg8Unorm, usage: .shaderRead)
        guard let luma = CVMetalTextureGetTexture(sourceLuma), let chroma = CVMetalTextureGetTexture(sourceChroma),
            let commands = commandQueue.makeCommandBuffer()
        else { throw RenderError.metal("no texture or command buffer") }
        var pass = DrawPass(commands: commands, luma: luma, chroma: chroma, uniforms: Uniforms(box: box, color: color))
        try draw(&pass, cropPipeline, to: target, viewport: nil, generated: nil)
        nonisolated(unsafe) let keepAlive: [Any] = [source, sourceLuma, sourceChroma, target]
        commit(commands, keepAlive: keepAlive, completion: completion)
    }

    /// The buffers and their textures in `keepAlive` live until the GPU completes.
    func commit(
        _ commands: MTLCommandBuffer, keepAlive: [Any], completion: @escaping @Sendable (Result<Double, Error>) -> Void
    ) {
        nonisolated(unsafe) let keepAlive = keepAlive
        let submitted = ProcessInfo.processInfo.systemUptime
        commands.addCompletedHandler { [profile] commands in
            _ = keepAlive
            if let error = commands.error {
                completion(.failure(error))
            } else {
                profile?.record([("GPU queue", commands.gpuStartTime - submitted)])
                completion(.success(commands.gpuEndTime - commands.gpuStartTime))
            }
        }
        commands.commit()
        // The cache keeps a texture of each buffer that it saw. This releases the ones that no frame uses.
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    /// Checks the formats, the sizes, and the box, and reads the color of the source.
    private func validate(source: CVPixelBuffer, output: CVPixelBuffer, box: RenderBox, generated: MTLTexture?) throws
        -> FrameColor
    {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        // The shaders convert 8-bit video range. The range comes from the pixel format, so another format is not rendered.
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard CVPixelBufferGetPixelFormatType(source) == format else {
            throw RenderError.unsupportedColor("pixel format of the source")
        }
        guard CVPixelBufferGetPixelFormatType(output) == format, CVPixelBufferGetWidth(output) == width,
            CVPixelBufferGetHeight(output) == height
        else {
            throw RenderError.metal("the output buffer does not agree with the source")
        }
        if let generated,
            generated.width != box.width || generated.height != box.height
                || generated.pixelFormat != Self.generatedPixelFormat
        {
            throw RenderError.metal(
                "the generated image does not have the size of the box and the format \(Self.generatedPixelFormat)")
        }
        guard box.width == Self.cropWidth, box.height == Self.cropHeight,
            box.x % 2 == 0, box.y % 2 == 0, box.x >= 0, box.y >= 0,
            box.x <= width - box.width, box.y <= height - box.height
        else { throw RenderError.invalidBox }
        return try FrameColor(buffer: source)
    }

    /// The state that the draws of one frame share.
    private struct DrawPass {
        let commands: MTLCommandBuffer
        let luma: MTLTexture
        let chroma: MTLTexture
        var uniforms: Uniforms
    }

    /// Draws into the viewport of `target`. Without a viewport the draw writes all of `target`, so its old contents are not loaded.
    private func draw(
        _ draw: inout DrawPass, _ pipeline: MTLRenderPipelineState, to target: MTLTexture, viewport: MTLViewport?,
        generated: MTLTexture?
    ) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = viewport == nil ? .dontCare : .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = draw.commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.metal("no render encoder")
        }
        if let viewport {
            encoder.setViewport(viewport)
            encoder.setScissorRect(
                MTLScissorRect(
                    x: Int(viewport.originX), y: Int(viewport.originY), width: Int(viewport.width),
                    height: Int(viewport.height)))
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(draw.luma, index: 0)
        encoder.setFragmentTexture(draw.chroma, index: 1)
        encoder.setFragmentTexture(generated, index: 2)
        encoder.setFragmentBytes(&draw.uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    func texture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, usage: MTLTextureUsage) throws
        -> CVMetalTexture
    {
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            buffer,
            [kCVMetalTextureUsage: usage.rawValue] as CFDictionary,
            format,
            CVPixelBufferGetWidthOfPlane(buffer, plane),
            CVPixelBufferGetHeightOfPlane(buffer, plane),
            plane,
            &texture
        )
        guard status == kCVReturnSuccess, let texture else {
            throw RenderError.metal("no texture for plane \(plane), status \(status)")
        }
        return texture
    }
}
