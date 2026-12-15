import CoreMedia
import Foundation

/// Check presentation order across frames and drops. Only frames have a callback time.
struct RecordingTimeline {
    private var presentation: CMTime?
    private var firstFrame: Double?
    private var lastFrame: Double?

    mutating func append(value: Int64, scale: Int32, arrival: Double? = nil) throws {
        guard scale > 0 else { throw RecorderError.file("invalid timescale") }
        let time = CMTime(value: value, timescale: scale)
        if let presentation, time < presentation { throw RecorderError.file("presentation time went backwards") }
        presentation = time
        guard let arrival else { return }
        guard arrival >= (lastFrame ?? 0) else { throw RecorderError.file("invalid callback time") }
        if firstFrame == nil { firstFrame = arrival }
        lastFrame = arrival
    }

    func verifyTargets(in directory: URL, end: StreamEnd) throws -> [TargetEvent]? {
        if end.targetsSHA256 == StreamEnd.noTargets {
            guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent(TargetLog.file).path)
            else { throw RecorderError.file("unexpected target log") }
            return nil
        }
        let contents = try TargetLog.read(directory: directory)
        guard contents.session.sessionID == end.sessionID, contents.digest == end.targetsSHA256 else {
            throw RecorderError.file("target log does not match the stream")
        }
        // A callback need not coincide with a key press. Each target interval must overlap the frame interval.
        for index in stride(from: 0, to: contents.events.count, by: 2) {
            guard let firstFrame, let lastFrame, contents.events[index].hostSeconds <= lastFrame,
                contents.events[index + 1].hostSeconds >= firstFrame
            else { throw RecorderError.file("target outside capture") }
        }
        return contents.events
    }
}
