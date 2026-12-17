import CoreMedia
import Foundation

/// Check presentation order across frames and drops. Only frames have a callback time.
struct RecordingTimeline {
    private var presentation: CMTime?
    private var lastArrival: Double?
    private var firstFrame: Double?
    private var lastFrame: Double?

    mutating func append(value: Int64, scale: Int32, arrival: Double? = nil) throws {
        guard scale > 0 else { throw RecorderError.file("invalid timescale") }
        let time = CMTime(value: value, timescale: scale)
        if let presentation, time < presentation { throw RecorderError.file("presentation time went backwards") }
        presentation = time
        guard let arrival else { return }
        guard arrival >= (lastArrival ?? 0) else { throw RecorderError.file("invalid callback time") }
        lastArrival = arrival
        if firstFrame == nil { firstFrame = time.seconds }
        lastFrame = time.seconds
    }

    func verifyTargets(in stream: URL, end: StreamEnd, metadata: CameraMetadata?) throws -> [TargetEvent]? {
        let directory = stream.deletingLastPathComponent()
        if end.targetsSHA256 == StreamEnd.noTargets {
            guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent(TargetLog.file).path)
            else { throw RecorderError.file("unexpected target log") }
            return nil
        }
        let contents = try TargetLog.read(directory: directory)
        guard contents.session.sessionID == end.sessionID, contents.digest == end.targetsSHA256 else {
            throw RecorderError.file("target log does not match the stream")
        }
        if let metadata {
            guard metadata.hostClock, let count = metadata.plannedTargets, contents.events.count / 2 <= count,
                (contents.session.scenario?.steps.count ?? count) == count
            else {
                throw RecorderError.file("capture clock or plan mismatch")
            }
        }
        // Compare the confirmed onset with frame PTS, never with callback arrival.
        for index in stride(from: 0, to: contents.events.count, by: 2) {
            guard let firstFrame, let lastFrame, let onset = contents.events[index].timing?.presentedSeconds,
                onset <= lastFrame,
                contents.events[index + 1].hostSeconds >= firstFrame
            else { throw RecorderError.file("target outside capture") }
        }
        return contents.events
    }
}
