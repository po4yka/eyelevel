import CoreMedia
import CoreVideo
import Foundation

/// The one source profile of the virtual camera. The host and the extension compile the same values.
enum VirtualCamera {
    static let name = "Eyelevel"
    static let extensionBundleID = "dev.po4yka.eyelevel.camera-extension"
    static let deviceID = UUID(uuidString: "6F1D2C0A-3B5E-4C7A-9E21-5A7B0E1C4D10")!
    static let sourceStreamID = UUID(uuidString: "6F1D2C0A-3B5E-4C7A-9E21-5A7B0E1C4D11")!
    static let sinkStreamID = UUID(uuidString: "6F1D2C0A-3B5E-4C7A-9E21-5A7B0E1C4D12")!

    static let width = 1280
    static let height = 720
    static let frameDuration = CMTime(value: 1, timescale: 30)
    // First candidate only: the output pixel format is open decision 3 (ROADMAP work 0.6).
    static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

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
