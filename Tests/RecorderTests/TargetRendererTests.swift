import Foundation
import Metal
import Testing

struct TargetRendererTests {
    @MainActor
    @Test func ringAtDisplayScale() throws {
        let renderer = try TargetRenderer()
        let device = try #require(renderer.layer.device)
        let queue = try #require(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 200, height: 160, mipmapped: false)
        descriptor.usage = .shaderWrite
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let offsets = [(0, -22), (0, 22), (-22, 0), (22, 0)]
        for direction in [Orientation.up, .down, .left, .right, nil] {
            let symbol = direction.map { FixationTarget(index: 0, x: 0.5, y: 0.5, orientation: $0) }
            let command = try #require(queue.makeCommandBuffer())
            try renderer.encode(
                symbol, size: CGSize(width: 100, height: 80), inset: 10, into: texture, command: command)
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed)
            var pixels = [UInt8](repeating: 0, count: 200 * 160 * 4)
            texture.getBytes(&pixels, bytesPerRow: 800, from: MTLRegionMake2D(0, 0, 200, 160), mipmapLevel: 0)
            for (side, offset) in zip(Orientation.allCases, offsets) {
                let color = pixels[((90 + offset.1) * 200 + 100 + offset.0) * 4]
                #expect(color == (direction == nil || direction == side ? 128 : 0))
            }
        }
    }
}
