import CoreMedia
import Foundation

/// The camera checksum covers this link. The linked index covers the display times and pixels.
struct ScreenTrack: Codable, Sendable {
    static let folder = "display"
    let pixels: [Int]
    let indexSHA256: String

    static func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let scale = min(1, 1280 / Double(max(width, height)))
        func even(_ value: Int) -> Int { max(2, 2 * Int((Double(value) * scale / 2).rounded())) }
        return (even(width), even(height))
    }

    static func budget(_ seconds: Double) -> Int64 {
        Int64((seconds + 15).rounded(.up)) * 30 * 1280 * 1280 * 3 / 2
    }

    func verify(
        in directory: URL, camera: CameraMetadata, first: StoredFrame?, display: [Int]?,
        visit: (StoredFrame) throws -> Void
    ) throws {
        guard camera.hostClock, let first, pixels.count == 2, pixels.allSatisfy({ (2...32768).contains($0) }),
            display == nil || display == pixels
        else { throw RecorderError.file("Screen and camera geometry or clock mismatch.") }
        let folder = directory.appendingPathComponent(Self.folder)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw RecorderError.file("Invalid screen directory.")
        }
        for name in [FrameStreamWriter.indexFile, FrameStreamWriter.framesFile] {
            try PlayerFiles.regular(folder.appendingPathComponent(name))
        }
        let expected = Self.size(pixels[0], pixels[1])
        var previous: CMTime?
        let result = try FrameStreamReader(directory: folder).verifyRaw { entry, _ in
            try Task.checkCancellation()
            if let frame = entry.frame {
                let time = frame.pts
                guard frame.planes[0].width == expected.width, frame.planes[0].height == expected.height,
                    time.seconds >= 0, time.seconds <= frame.hostSeconds,
                    previous.map({ $0 < time }) ?? (time <= first.pts)
                else { throw RecorderError.file("Invalid display time or dimensions.") }
                previous = time
                try visit(frame)
            }
            if let end = entry.end {
                guard end.sessionID == camera.sessionID, end.indexSHA256 == indexSHA256,
                    end.targetsSHA256 == StreamEnd.noTargets
                else { throw RecorderError.file("Screen recording does not match the camera.") }
            }
        }
        guard result.intact, result.metadata == nil, result.dropped == 0, result.quality.changes == 0 else {
            throw RecorderError.file("Screen recording failed verification.")
        }
    }
}

extension StoredFrame {
    var pts: CMTime { CMTime(value: presentationValue, timescale: presentationTimescale) }
}
