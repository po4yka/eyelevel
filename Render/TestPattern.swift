import CoreVideo
import Foundation

/// A frame of eight vertical color bars with known values, for a test of an output pixel format in a client. It has no camera image.
enum TestPattern {
    /// White, yellow, cyan, green, magenta, red, blue, black, as R'G'B' of 0 or 255. Black and white show a range error, the colors show a matrix error.
    static let bars: [[UInt8]] = [
        [255, 255, 255], [255, 255, 0], [0, 255, 255], [0, 255, 0], [255, 0, 255], [255, 0, 0], [0, 0, 255], [0, 0, 0],
    ]

    /// Y'CbCr of Rec. 709 for an R'G'B' color, in video range or in full range.
    static func yCbCr(_ color: [UInt8], fullRange: Bool) -> [UInt8] {
        let (red, green, blue) = (Double(color[0]) / 255, Double(color[1]) / 255, Double(color[2]) / 255)
        let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let (blueDifference, redDifference) = ((blue - luma) / 1.8556, (red - luma) / 1.5748)
        let values =
            fullRange
            ? [255 * luma, 128 + 255 * blueDifference, 128 + 255 * redDifference]
            : [16 + 219 * luma, 128 + 224 * blueDifference, 128 + 224 * redDifference]
        return values.map { UInt8(min(255, max(0, $0.rounded()))) }
    }

    /// The bytes of one pixel of a bar in each plane of the format: luma and chroma pair, or one BGRA pixel. `nil` for a format that is not a candidate.
    static func pixel(of bar: Int, format: OSType) -> [[UInt8]]? {
        let color = bars[bar]
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            let values = yCbCr(color, fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            return [[values[0]], [values[1], values[2]]]
        case kCVPixelFormatType_32BGRA: return [[color[2], color[1], color[0], 255]]
        default: return nil
        }
    }

    private static func pixels(format: OSType) -> [[[UInt8]]]? {
        let pixels = bars.indices.compactMap { pixel(of: $0, format: format) }
        return pixels.count == bars.count ? pixels : nil
    }

    /// A buffer with the bars and the Rec. 709 color attachments.
    static func makeBuffer(format: OSType, width: Int, height: Int, attributes: [CFString: Any]) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &created)
        guard let buffer = created, let pixels = pixels(format: format) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<max(1, CVPixelBufferGetPlaneCount(buffer)) {
            let isPlanar = CVPixelBufferIsPlanar(buffer)
            let base =
                isPlanar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer)
            let stride =
                isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
            let rows = isPlanar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : height
            let columns = isPlanar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : width
            guard let bytes = base?.assumingMemoryBound(to: UInt8.self) else { return nil }
            for row in 0..<rows {
                for column in 0..<columns {
                    let values = pixels[column * bars.count / columns][plane]
                    for (offset, value) in values.enumerated() {
                        bytes[row * stride + column * values.count + offset] = value
                    }
                }
            }
        }
        for (key, value) in [
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        return buffer
    }

    /// The number of bars whose center pixel in the buffer is different from the pattern, or `nil` when the buffer is not a pattern format.
    static func wrongBars(in buffer: CVPixelBuffer) -> Int? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard let pixels = pixels(format: format) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let isPlanar = CVPixelBufferIsPlanar(buffer)
        return bars.indices.count { bar in
            pixels[bar].enumerated().contains { plane, values in
                let base =
                    isPlanar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer)
                let stride =
                    isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
                let rows = isPlanar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
                let columns = isPlanar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
                guard let bytes = base?.assumingMemoryBound(to: UInt8.self) else { return true }
                let column = (2 * bar + 1) * columns / (2 * bars.count)
                let start = rows / 2 * stride + column * values.count
                return values.indices.contains { bytes[start + $0] != values[$0] }
            }
        }
    }
}
