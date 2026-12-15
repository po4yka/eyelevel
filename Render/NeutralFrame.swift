import CoreVideo
import Foundation

/// Check visible bytes only. Padding is not part of the image.
enum NeutralFrame {
    enum State { case neutral, live, invalid }

    private static let black = [UInt8](repeating: 16, count: VirtualCamera.width)
    private static let chroma = [UInt8](repeating: 128, count: VirtualCamera.width)

    static func inspect(_ buffer: CVPixelBuffer) -> State {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            CVPixelBufferGetWidth(buffer) == VirtualCamera.width,
            CVPixelBufferGetHeight(buffer) == VirtualCamera.height,
            CVPixelBufferGetPlaneCount(buffer) == 2,
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return .invalid }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        for (plane, reference) in [black, chroma].enumerated() {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let height = VirtualCamera.height >> plane
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane),
                CVPixelBufferGetHeightOfPlane(buffer, plane) == height,
                CVPixelBufferGetWidthOfPlane(buffer, plane) == VirtualCamera.width >> plane,
                stride >= reference.count
            else { return .invalid }
            let equal = reference.withUnsafeBytes { row in
                guard let address = row.baseAddress else { return false }
                return (0..<height).allSatisfy { memcmp(base.advanced(by: $0 * stride), address, row.count) == 0 }
            }
            if !equal { return .live }
        }
        guard
            CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
                == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String,
            CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) as? String
                == kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
            CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
                == kCVImageBufferTransferFunction_ITU_R_709_2 as String
        else { return .invalid }
        return .neutral
    }
}
