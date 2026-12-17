import CoreMedia
import CoreVideo
import Foundation

/// The one source profile of the virtual camera. The host and the extension compile the same values.
enum VirtualCamera {
    static let name = "Eyelevel"
    static let extensionBundleID = "dev.po4yka.eyelevel.camera-extension"
    static let deviceID = identifier(0x10)
    static let sourceStreamID = identifier(0x11)
    static let sinkStreamID = identifier(0x12)

    private static func identifier(_ suffix: UInt8) -> UUID {
        UUID(uuid: (0x6F, 0x1D, 0x2C, 0x0A, 0x3B, 0x5E, 0x4C, 0x7A, 0x9E, 0x21, 0x5A, 0x7B, 0x0E, 0x1C, 0x4D, suffix))
    }

    static let width = 1280
    static let height = 720
    static let frameDuration = CMTime(value: 1, timescale: 30)
    // First candidate only: the output pixel format is open decision 3 (ROADMAP work 0.6).
    static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

    /// The producer of the sink is not verified, so the extension forwards only a frame of the source profile.
    static func accepts(_ sample: CMSampleBuffer) -> Bool {
        guard let buffer = sample.imageBuffer else { return false }
        return CVPixelBufferGetWidth(buffer) == width && CVPixelBufferGetHeight(buffer) == height
            && CVPixelBufferGetPixelFormatType(buffer) == pixelFormat
    }

    static var pixelBufferAttributes: [CFString: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
    }
}
