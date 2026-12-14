import CoreVideo
import Testing

struct TestPatternTests {
    @Test("The values of the bars are those of Rec. 709 in each range")
    func values() {
        // Independent values: white, red, and black, calculated by hand from the Rec. 709 equations.
        #expect(TestPattern.yCbCr([255, 255, 255], fullRange: false) == [235, 128, 128])
        #expect(TestPattern.yCbCr([255, 0, 0], fullRange: false) == [63, 102, 240])
        #expect(TestPattern.yCbCr([0, 0, 0], fullRange: false) == [16, 128, 128])
        #expect(TestPattern.yCbCr([255, 255, 255], fullRange: true) == [255, 128, 128])
        #expect(TestPattern.yCbCr([255, 0, 0], fullRange: true) == [54, 99, 255])
        #expect(TestPattern.pixel(of: 5, format: kCVPixelFormatType_32BGRA) == [[0, 0, 255, 255]])
        #expect(TestPattern.pixel(of: 0, format: kCVPixelFormatType_422YpCbCr8) == nil)
    }

    @Test(
        "A buffer of each candidate format has the pattern, and a changed pixel is found",
        arguments: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA,
        ])
    func buffer(format: OSType) throws {
        let buffer = try #require(TestPattern.makeBuffer(format: format, width: 1280, height: 720, attributes: [:]))
        #expect(TestPattern.wrongBars(in: buffer) == 0)
        #expect(CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) != nil)

        // The center of the red bar, bar 5, in the first plane.
        CVPixelBufferLockBaseAddress(buffer, [])
        let isPlanar = CVPixelBufferIsPlanar(buffer)
        let base = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        let stride = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let bytes = try #require(base).assumingMemoryBound(to: UInt8.self)
        bytes[360 * stride + 880 * (isPlanar ? 1 : 4)] ^= 0x40
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(TestPattern.wrongBars(in: buffer) == 1)
    }
}
