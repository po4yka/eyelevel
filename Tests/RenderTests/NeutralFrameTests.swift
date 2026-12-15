import CoreVideo
import Foundation
import Testing

struct NeutralFrameTests {
    @Test("Neutral video has black luma, neutral chroma and all three color keys")
    func neutral() throws {
        let buffer = try #require(
            TestPattern.makeBuffer(
                format: VirtualCamera.pixelFormat, width: VirtualCamera.width, height: VirtualCamera.height,
                attributes: [:]))
        #expect(NeutralFrame.inspect(buffer) == .live)
        try fill(buffer)
        #expect(NeutralFrame.inspect(buffer) == .neutral)
        for plane in 0...1 {
            try fill(buffer, damaged: plane)
            #expect(NeutralFrame.inspect(buffer) == .live)
        }
        try fill(buffer)
        for key in [kCVImageBufferYCbCrMatrixKey, kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey] {
            let value = try #require(CVBufferCopyAttachment(buffer, key, nil))
            CVBufferRemoveAttachment(buffer, key)
            #expect(NeutralFrame.inspect(buffer) == .invalid)
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
    }

    private func fill(_ buffer: CVPixelBuffer, damaged: Int? = nil) throws {
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, plane == 0 ? 16 : 128, stride * height)
            if damaged == plane {
                base.storeBytes(
                    of: UInt8(1), toByteOffset: (height - 1) * stride + VirtualCamera.width - 1, as: UInt8.self)
            }
        }
    }
}
