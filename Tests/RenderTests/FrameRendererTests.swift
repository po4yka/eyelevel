import CoreVideo
import Foundation
import Metal
import Testing

struct FrameRendererTests {
    static let width = VirtualCamera.width
    static let height = VirtualCamera.height
    static let box = RenderBox(x: 512, y: 296, width: FrameRenderer.cropWidth, height: FrameRenderer.cropHeight)

    @Test("Identity on noise: exact outside the box and where the mask is 0, only rounding in the box")
    func identity() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.noise(seed: 7))
        let output = try Self.makeBuffer(.empty)
        try await Self.render(renderer, source, output, generated: nil)

        for plane in 0...1 {
            let difference = try Self.difference(source, output, plane: plane)
            #expect(difference.outsideBox == 0, "plane \(plane): pixels outside the box changed")
            #expect(difference.borderRing == 0, "plane \(plane): pixels where the mask is 0 changed")
            #expect(difference.insideBox <= 1, "plane \(plane): more than rounding inside the box")
        }
    }

    @Test("A crop in a texture of the caller gives the same output as the crop inside the renderer")
    func cropForGenerator() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.noise(seed: 7))
        let inside = try Self.makeBuffer(.empty)
        let outside = try Self.makeBuffer(.empty)
        try await Self.render(renderer, source, inside, generated: nil)

        let target = try Self.makeGeneratedTexture(renderer.device, value: 0, usage: [.renderTarget, .shaderRead])
        nonisolated(unsafe) let (work, texture) = (source, target)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double, Error>) in
            do {
                try renderer.crop(source: work, box: Self.box, into: texture) { continuation.resume(with: $0) }
            } catch {
                continuation.resume(throwing: error)
            }
        }
        try await Self.render(renderer, source, outside, generated: target)

        for plane in 0...1 {
            let difference = try Self.difference(inside, outside, plane: plane)
            #expect(difference.outsideBox == 0 && difference.borderRing == 0 && difference.insideBox == 0)
        }
    }

    @Test("The blend is in linear light")
    func linearLightBlend() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.black)
        let output = try Self.makeBuffer(.empty)
        let white = try Self.makeGeneratedTexture(renderer.device, value: 1)
        try await Self.render(renderer, source, output, generated: white)

        // The pixel center is 9.5 pixels from the left edge of the box: mask (9.5 - 2) / 16 = 0.46875.
        // Linear 0.46875 is Rec. 709 1.099 * 0.46875^0.45 - 0.099 = 0.6825: luma 16 + 219 * 0.6825 = 165.5.
        // A blend of the non-linear values gives 16 + 219 * 0.46875 = 118.7.
        let luma = try Self.pixel(output, plane: 0, x: Self.box.x + 9, y: Self.box.y + Self.box.height / 2, channel: 0)
        #expect(abs(Int(luma) - 165) <= 1)
    }

    @Test("A gray generated image replaces the center of the box and nothing outside the mask")
    func generatedGray() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.noise(seed: 11))
        let output = try Self.makeBuffer(.empty)
        let gray = try Self.makeGeneratedTexture(renderer.device, value: 0.5)
        try await Self.render(renderer, source, output, generated: gray)

        for plane in 0...1 {
            let difference = try Self.difference(source, output, plane: plane)
            #expect(difference.outsideBox == 0)
            #expect(difference.borderRing == 0)
            #expect(difference.insideBox > 1, "plane \(plane): the composite did not write the box")
        }
        // sRGB 0.5 is linear 0.2140, which is Rec. 709 0.4502: luma 16 + 219 * 0.4502 = 114.6. Gray has chroma 128.
        let center = (x: Self.box.x + Self.box.width / 2, y: Self.box.y + Self.box.height / 2)
        let luma = try Self.pixel(output, plane: 0, x: center.x, y: center.y, channel: 0)
        #expect(abs(Int(luma) - 115) <= 1)
        for channel in 0...1 {
            let chroma = try Self.pixel(output, plane: 1, x: center.x / 2, y: center.y / 2, channel: channel)
            #expect(abs(Int(chroma) - 128) <= 1)
        }
    }

    @Test("A frame without color attachments is not rendered")
    func missingColor() throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.noise(seed: 3), withColor: false)
        let output = try Self.makeBuffer(.empty)
        let error = #expect(throws: RenderError.self) {
            try renderer.render(source: source, output: output, box: Self.box) { _ in }
        }
        guard case .unsupportedColor = error else {
            Issue.record("wrong error: \(String(describing: error))")
            return
        }
    }

    @Test func nonPropagatingColor() throws {
        let source = try Self.makeBuffer(.black)
        let output = try Self.makeBuffer(.empty, withColor: false)
        let keys = [kCVImageBufferYCbCrMatrixKey, kCVImageBufferTransferFunctionKey, kCVImageBufferColorPrimariesKey]
        for key in keys {
            let value = try #require(CVBufferCopyAttachment(source, key, nil))
            CVBufferSetAttachment(source, key, value, .shouldNotPropagate)
        }
        let vendor = "vendor" as CFString
        CVBufferSetAttachment(source, vendor, "private" as CFString, .shouldNotPropagate)
        CVBufferSetAttachment(output, vendor, "old" as CFString, .shouldPropagate)
        FrameColor.copyAttachments(from: source, to: output)
        let expected = try FrameColor(buffer: source)
        #expect(try FrameColor(buffer: output) == expected)
        #expect(CVBufferCopyAttachment(output, vendor, nil) == nil)
        for key in keys {
            var mode = CVAttachmentMode.shouldNotPropagate
            _ = CVBufferCopyAttachment(output, key, &mode)
            #expect(mode == .shouldPropagate)
        }
    }

    @Test("A box with an odd or out-of-bounds origin is rejected")
    func oddBox() throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.noise(seed: 3))
        let output = try Self.makeBuffer(.empty)
        for (x, y) in [(Self.box.x + 1, Self.box.y), (Int.max - 1, 0), (0, Int.max - 1)] {
            var box = Self.box
            (box.x, box.y) = (x, y)
            let error = #expect(throws: RenderError.self) {
                try renderer.render(source: source, output: output, box: box) { _ in }
            }
            guard case .invalidBox = error else {
                Issue.record("wrong error: \(String(describing: error))")
                return
            }
        }
    }

    // MARK: Helpers

    private static func render(
        _ renderer: FrameRenderer, _ source: CVPixelBuffer, _ output: CVPixelBuffer, generated: MTLTexture?,
        box: RenderBox = Self.box
    ) async throws {
        nonisolated(unsafe) let (source, output, generated) = (source, output, generated)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double, Error>) in
            do {
                try renderer.render(source: source, output: output, box: box, generated: generated) {
                    continuation.resume(with: $0)
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    enum Content {
        case empty
        /// Noise has no structure that a wrong copy can keep by accident.
        case noise(seed: UInt64)
        /// Luma 16, chroma 128.
        case black
    }

    /// A video range frame.
    private static func makeBuffer(_ content: Content, withColor: Bool = true, size: CaptureSize = .hd) throws
        -> CVPixelBuffer
    {
        let (width, height) = (size.width, size.height)
        var attributes = VirtualCamera.pixelBufferAttributes
        attributes[kCVPixelBufferWidthKey] = width
        attributes[kCVPixelBufferHeightKey] = height
        var created: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, VirtualCamera.pixelFormat, attributes as CFDictionary, &created)
        let buffer = try #require(created)
        if withColor {
            CVBufferSetAttachment(
                buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(
                buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(
                buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        }
        if case .empty = content { return buffer }
        var state: UInt64 = if case .noise(let seed) = content { seed } else { 0 }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(
                to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let range: UInt64 = plane == 0 ? 220 : 225  // Luma 16...235, chroma 16...240.
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                for x in 0..<CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane + 1) {
                    if case .black = content {
                        base[y * stride + x] = plane == 0 ? 16 : 128
                    } else {
                        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                        base[y * stride + x] = UInt8(16 + (state >> 33) % range)
                    }
                }
            }
        }
        return buffer
    }

    private static func makeGeneratedTexture(
        _ device: MTLDevice, value: Float, usage: MTLTextureUsage = .shaderRead
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: FrameRenderer.generatedPixelFormat, width: box.width, height: box.height, mipmapped: false)
        descriptor.usage = usage
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pixels = [Float16](repeating: Float16(value), count: box.width * box.height * 4)
        texture.replace(
            region: MTLRegionMake2D(0, 0, box.width, box.height), mipmapLevel: 0, withBytes: pixels,
            bytesPerRow: box.width * 8)
        return texture
    }

    private static func pixel(_ buffer: CVPixelBuffer, plane: Int, x: Int, y: Int, channel: Int) throws -> UInt8 {
        try #require(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(to: UInt8.self)
        return base[y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) + x * (plane + 1) + channel]
    }

    private struct PlaneDifference {
        var outsideBox = 0
        var borderRing = 0
        var insideBox = 0
    }

    /// Lock each plane once for the full comparison.
    private static func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer, plane: Int) throws -> PlaneDifference {
        try #require(CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
        try #require(CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let left = try #require(CVPixelBufferGetBaseAddressOfPlane(a, plane)).assumingMemoryBound(to: UInt8.self)
        let right = try #require(CVPixelBufferGetBaseAddressOfPlane(b, plane)).assumingMemoryBound(to: UInt8.self)
        let leftStride = CVPixelBufferGetBytesPerRowOfPlane(a, plane)
        let rightStride = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
        let scale = plane + 1  // The chroma plane has half the size and two channels.
        var result = PlaneDifference()
        for y in 0..<height / scale {
            for x in 0..<width / scale {
                let (lumaX, lumaY) = (x * scale, y * scale)
                let inBox = lumaX >= box.x && lumaX < box.x + box.width && lumaY >= box.y && lumaY < box.y + box.height
                // The mask is 0 for the two luma pixels, which is one chroma block, next to each edge of the box.
                let inRing =
                    inBox
                    && (lumaX < box.x + 2 || lumaX >= box.x + box.width - 2 || lumaY < box.y + 2
                        || lumaY >= box.y + box.height - 2)
                for channel in 0..<scale {
                    let column = x * scale + channel
                    let delta = abs(Int(left[y * leftStride + column]) - Int(right[y * rightStride + column]))
                    if !inBox {
                        result.outsideBox = max(result.outsideBox, delta)
                    } else if inRing {
                        result.borderRing = max(result.borderRing, delta)
                    } else {
                        result.insideBox = max(result.insideBox, delta)
                    }
                }
            }
        }
        return result
    }
}

extension FrameRendererTests {
    @Test("Scale both views after the full-size composite and select the source for a late bypass")
    func publicationScale() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.black, size: .fullHD)
        let composite = try Self.makeBuffer(.empty, size: .fullHD)
        let white = try Self.makeGeneratedTexture(renderer.device, value: 1)
        try await Self.render(renderer, source, composite, generated: white, box: CaptureSize.fullHD.box)
        FrameColor.copyAttachments(from: source, to: composite)
        let buffers = PublicationBuffers(
            source: try Self.makeBuffer(.empty, withColor: false),
            composite: try Self.makeBuffer(.empty, withColor: false))
        try await Self.scale(renderer, source, composite, buffers)
        let normal = buffers.select(bypass: false)
        let bypass = buffers.select(bypass: true)
        #expect(try Self.pixel(normal, plane: 0, x: 640, y: 360, channel: 0) == 235)
        #expect(try Self.pixel(normal, plane: 0, x: 740, y: 360, channel: 0) == 16)
        #expect(try Self.pixel(bypass, plane: 0, x: 640, y: 360, channel: 0) == 16)
        #expect(try FrameColor(buffer: normal) == FrameColor(buffer: source))
        #expect(try FrameColor(buffer: bypass) == FrameColor(buffer: source))
    }

    @Test("A frame that starts in bypass needs only one scaled copy and keeps both chroma channels")
    func scaledBypass() async throws {
        let renderer = try FrameRenderer()
        let bars = try #require(
            TestPattern.makeBuffer(
                format: VirtualCamera.pixelFormat,
                width: 1920, height: 1080,
                attributes: [
                    kCVPixelBufferIOSurfacePropertiesKey: [:],
                    kCVPixelBufferMetalCompatibilityKey: true,
                ]))
        let output = try Self.makeBuffer(.black)
        let buffers = PublicationBuffers(source: output, composite: output)
        try await Self.scale(renderer, bars, bars, buffers)
        #expect(TestPattern.wrongBars(in: output) == 0)
        #expect(throws: RenderError.self) {
            try renderer.downscale(source: output, composite: output, into: buffers) { _ in }
        }
    }

    private static func scale(
        _ renderer: FrameRenderer, _ source: CVPixelBuffer, _ composite: CVPixelBuffer,
        _ buffers: PublicationBuffers
    ) async throws {
        nonisolated(unsafe) let work = (source, composite, buffers)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double, Error>) in
            do {
                try renderer.downscale(source: work.0, composite: work.1, into: work.2) {
                    continuation.resume(with: $0)
                }
            } catch { continuation.resume(throwing: error) }
        }
    }

}

extension FrameRendererTests {
    @Test func saturatedRed() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.black)
        let output = try Self.makeBuffer(.empty)
        let texture = try Self.makeGeneratedTexture(renderer.device, value: 0)
        var red = [Float16](repeating: 0, count: Self.box.width * Self.box.height * 4)
        for i in stride(from: 0, to: red.count, by: 4) { red[i] = 1 }
        texture.replace(
            region: MTLRegionMake2D(0, 0, Self.box.width, Self.box.height), mipmapLevel: 0,
            withBytes: red, bytesPerRow: Self.box.width * 8)
        for (matrix, expected) in [
            (kCVImageBufferYCbCrMatrix_ITU_R_601_4, [81, 90, 240]),
            (kCVImageBufferYCbCrMatrix_ITU_R_709_2, [63, 102, 240]),
        ] {
            CVBufferSetAttachment(source, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
            try await Self.render(renderer, source, output, generated: texture)
            let values = try [
                Self.pixel(output, plane: 0, x: 640, y: 360, channel: 0),
                Self.pixel(output, plane: 1, x: 320, y: 180, channel: 0),
                Self.pixel(output, plane: 1, x: 320, y: 180, channel: 1),
            ]
            for (value, target) in zip(values, expected) { #expect(abs(Int(value) - target) <= 1) }
        }
    }

    @Test func transferAndScale() async throws {
        let renderer = try FrameRenderer()
        let source = try Self.makeBuffer(.black)
        let output = try Self.makeBuffer(.empty)
        CVBufferSetAttachment(
            source, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        let gray = try Self.makeGeneratedTexture(renderer.device, value: 0.5)
        try await Self.render(renderer, source, output, generated: gray)
        #expect(abs(Int(try Self.pixel(output, plane: 0, x: 640, y: 360, channel: 0)) - 126) <= 1)
        let input = try Self.makeBuffer(.black, size: .fullHD)
        try #require(CVPixelBufferLockBaseAddress(input, []) == kCVReturnSuccess)
        if let base = CVPixelBufferGetBaseAddressOfPlane(input, 0) {
            for row in 0..<4 {
                for x in 0..<1920 {
                    (base + row * CVPixelBufferGetBytesPerRowOfPlane(input, 0) + x)
                        .storeBytes(of: UInt8(x.isMultiple(of: 2) ? 16 : 232), as: UInt8.self)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(input, [])
        try await Self.scale(renderer, input, input, PublicationBuffers(source: output, composite: output))
        for (x, target) in [70, 70, 178, 178].enumerated() {
            #expect(abs(Int(try Self.pixel(output, plane: 0, x: x, y: 0, channel: 0)) - target) <= 1)
        }
    }
}
