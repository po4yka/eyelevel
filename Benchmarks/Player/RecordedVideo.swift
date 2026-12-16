import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Retain frame metadata for random access, never the decoded recording.
final class RecordedVideo {
    let timeline: PlayerTimeline
    private let frames: [StoredFrame]
    private let file: FileHandle

    init(directory: URL) throws {
        var entries: [StoredFrame] = []
        var gaps = Set<Int>()
        let report = try FrameStreamReader(directory: directory).verify { entry, _ in
            try Task.checkCancellation()
            if let frame = entry.frame { entries.append(frame) }
            if entry.dropped != nil { gaps.insert(entries.count) }
        }
        guard report.failed == 0 else { throw LocalFailure("Recording checksum failed.") }
        timeline = try PlayerTimeline(
            times: entries.map { CMTime(value: $0.presentationValue, timescale: $0.presentationTimescale) }, gaps: gaps)
        frames = entries
        file = try FileHandle(forReadingFrom: directory.appendingPathComponent(FrameStreamWriter.framesFile))
    }

    func image(_ index: Int) throws -> CIImage {
        let frame = frames[index]
        let planes = try FrameStreamReader.verifiedPlanes(frame, from: file)
        let size = frame.planes[0]
        var result: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, size.width, size.height, frame.pixelFormat, nil, &result) == kCVReturnSuccess,
            let buffer = result
        else { throw LocalFailure("Cannot allocate a recording frame.") }
        try frame.copyPlanes(planes, into: buffer)
        return CIImage(cvPixelBuffer: buffer)
    }
}
