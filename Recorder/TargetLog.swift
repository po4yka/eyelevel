import Foundation

/// The display that showed the targets, and the clock of the frames. A later step needs them to make a gaze label from a screen position.
struct TargetSession: Codable, Equatable {
    let displayName: String
    let widthPoints: Double
    let heightPoints: Double
    /// The height of the camera housing at the top of the screen. A target center is at `topInsetPoints + y * (heightPoints - topInsetPoints)` from the top.
    let topInsetPoints: Double
    /// The pixels of the display mode.
    let widthPixels: Int
    let heightPixels: Int
    /// The size that the display reports. It is not a calibration.
    let widthMillimeters: Double
    let heightMillimeters: Double
    /// The outer diameter of the symbol.
    let symbolPoints: Double
    /// True when the presentation timestamps of the frames and the times of the events are on one clock.
    let captureTimestampsOnHostClock: Bool
}

/// One line of `targets.jsonl`: the session on the first line, then the events, then the count of events on the last line.
struct TargetLine: Codable, Equatable {
    var session: TargetSession?
    var event: TargetEvent?
    var end: Int?
}

/// Writes the target events of one session. One thread calls it.
final class TargetLog {
    static let file = "targets.jsonl"

    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var events = 0

    init(directory: URL, session: TargetSession) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        handle = try createRecordingFile(directory.appendingPathComponent(Self.file))
        encoder.outputFormatting = .sortedKeys
        try write(TargetLine(session: session))
    }

    func append(_ event: TargetEvent) throws {
        try write(TargetLine(event: event))
        events += 1
    }

    /// Writes the end record. A log that stopped before its end does not have it.
    func close() throws {
        try write(TargetLine(end: events))
        try handle.close()
    }

    private func write(_ line: TargetLine) throws {
        var data = try encoder.encode(line)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    /// Gives an error for a log that is not complete.
    static func read(directory: URL) throws -> (session: TargetSession, events: [TargetEvent]) {
        let decoder = JSONDecoder()
        let lines = try Data(contentsOf: directory.appendingPathComponent(file)).split(separator: 0x0A)
            .map { try decoder.decode(TargetLine.self, from: $0) }
        let events = lines.dropFirst().dropLast().compactMap(\.event)
        guard lines.count >= 2, let session = lines.first?.session, lines.last?.end == events.count,
            events.count == lines.count - 2
        else { throw RecorderError.file("the target log is not complete") }
        return (session, events)
    }
}
