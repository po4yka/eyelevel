import Foundation
import Metal
import Testing

struct TargetRendererTests {
    @MainActor
    @Test func arrowAtDisplayScale() throws {
        let renderer = try TargetRenderer()
        let device = try #require(renderer.layer.device)
        let queue = try #require(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 200, height: 160, mipmapped: false)
        descriptor.usage = .shaderWrite
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        func pixels(_ symbol: FixationSymbol?) throws -> [UInt8] {
            let command = try #require(queue.makeCommandBuffer())
            try renderer.encode(
                symbol, size: CGSize(width: 100, height: 80), inset: 10, into: texture, command: command)
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed)
            var bytes = [UInt8](repeating: 0, count: 200 * 160 * 4)
            texture.getBytes(&bytes, bytesPerRow: 800, from: MTLRegionMake2D(0, 0, 200, 160), mipmapLevel: 0)
            return bytes
        }
        let blank = try pixels(nil)
        #expect(blank.enumerated().allSatisfy { $0.offset % 4 == 3 ? $0.element == 255 : $0.element == 128 })
        var dot: [UInt8]?
        for direction in Orientation.allCases {
            let target = FixationTarget(index: 0, x: 0.5, y: 0.5, orientation: direction)
            let arrow = try pixels(FixationSymbol(target: target, directional: true))
            checkArrow(arrow, direction: direction)
            let timed = try pixels(FixationSymbol(target: target, directional: false))
            #expect(timed[(90 * 200 + 100) * 4] < 50)
            #expect(timed[(90 * 200 + 112) * 4] == 255)
            if let dot { #expect(timed == dot) }
            dot = timed
        }
    }

    private func checkArrow(_ bytes: [UInt8], direction: Orientation) {
        // At 2x scale the inset puts the center at (100, 90). Check both arms of the arrowhead.
        func blue(_ x: Int, _ y: Int) -> UInt8 { bytes[((90 + y) * 200 + 100 + x) * 4] }
        #expect(blue(0, 0) < 50 && blue(21, 0) == 255)
        #expect(blue(32, 0) > 180 && blue(41, 0) == 128)
        for (side, vector) in zip(Orientation.allCases, [(0, -1), (0, 1), (-1, 0), (1, 0)]) {
            let (x, y) = vector
            let a = blue(5 * x - 8 * y, 5 * y + 8 * x)
            let b = blue(5 * x + 8 * y, 5 * y - 8 * x)
            #expect((a < 50 && b < 50) == (direction == side))
        }
    }
}
