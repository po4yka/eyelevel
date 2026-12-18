import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Retain frame metadata for random access, never the decoded recording.
final class RecordedVideo {
    let timeline: PlayerTimeline
    private let frames: [StoredFrame]
    private let file: FileHandle
    private let screenFrames: [StoredFrame]
    private let screenFile: FileHandle?

    init(directory: URL) throws {
        var sessionID: UUID?
        var entries: [StoredFrame] = []
        var gaps = Set<Int>()
        var display: [StoredFrame] = []
        let report = try FrameStreamReader(directory: directory).verifyCamera(
            screen: { display.append($0) },
            visit: { entry, _ in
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
            })
        guard report.failed == 0 else { throw LocalFailure("Recording checksum failed.") }
        var result = try PlayerTimeline(times: entries.map(\.pts), gaps: gaps, sessionID: sessionID)
        result.metadata = report.metadata
        if report.metadata?.audio != nil { result.audioDirectory = directory }
        result.displayPixels = report.metadata?.screen?.pixels
        screenFrames = display
        screenFile =
            display.isEmpty
            ? nil
            : try FileHandle(
                forReadingFrom:
                    directory.appendingPathComponent(ScreenTrack.folder).appendingPathComponent(
                        FrameStreamWriter.framesFile))
        try Self.configure(&result, report: report)
        timeline = result
        frames = entries
        file = try FileHandle(forReadingFrom: directory.appendingPathComponent(FrameStreamWriter.framesFile))
    }

    private static func configure(_ result: inout PlayerTimeline, report: FrameStreamReader.Report) throws {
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
    }

    func entry(_ index: Int) -> StoredFrame { frames[index] }

    func image(_ index: Int) throws -> CIImage {
        try Self.image(frames[index], from: file)
    }

    func screenEntry(_ index: Int) -> StoredFrame? {
        let time = frames[index].pts
        var low = 0
        var high = screenFrames.count
        while low < high {
            let mid = (low + high) / 2
            if screenFrames[mid].pts <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? screenFrames[low - 1] : nil
    }

    func screenImage(_ entry: StoredFrame) throws -> CIImage {
        guard let screenFile else { throw LocalFailure("No display recording.") }
        return try Self.image(entry, from: screenFile)
    }

    private static func image(_ frame: StoredFrame, from file: FileHandle) throws -> CIImage {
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
