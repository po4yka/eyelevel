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
        var sessionID: UUID?
        var entries: [StoredFrame] = []
        var gaps = Set<Int>()
        let report = try FrameStreamReader(directory: directory).verify { entry, _ in
            try Task.checkCancellation()
            if let frame = entry.frame {
                if let previous = entries.last,
                    frame.pixelFormat != previous.pixelFormat
                        || frame.planes[0].width != previous.planes[0].width
                        || frame.planes[0].height != previous.planes[0].height || frame.effects != previous.effects
                {
                    gaps.insert(entries.count)
                }
                entries.append(frame)
            }
            if let end = entry.end { sessionID = end.sessionID }
            if entry.dropped != nil { gaps.insert(entries.count) }
        }
        guard report.failed == 0 else { throw LocalFailure("Recording checksum failed.") }
        var result = try PlayerTimeline(
            times: entries.map { CMTime(value: $0.presentationValue, timescale: $0.presentationTimescale) }, gaps: gaps,
            sessionID: sessionID)
        result.metadata = report.metadata
        result.captureUsable = report.usable
        result.dropCount = report.dropped
        if let log = report.targets {
            result.displayPixels = [log.session.widthPixels, log.session.heightPixels]
            result.targets = try PlayerVisit.index(log, times: result.times)
        }
        if let profile = report.metadata?.profile {
            guard report.quality.changes == 0 else { throw GeometryFailure.camera }
            result.calibratedCamera = try JSONDecoder().decode(NormalizationCamera.self, from: Data(profile.utf8))
        }
        timeline = result
        frames = entries
        file = try FileHandle(forReadingFrom: directory.appendingPathComponent(FrameStreamWriter.framesFile))
    }

    func entry(_ index: Int) -> StoredFrame { frames[index] }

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
