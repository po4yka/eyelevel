import CoreMedia
import Foundation

/// Three independent writers. Only a complete set of verified stream ends can identify a session.
final class StreamGroup: @unchecked Sendable {
    static let names = ["a", "b", "c"]
    static let file = "session.json"
    let id = UUID()
    let directory: URL
    private let writers: [FrameStreamWriter]
    private let lock = NSLock()
    private var busy = Set<Int>()
    private var stopped = false
    private var failed = false

    struct End: Codable {
        let sessionID: UUID
        let streams: [StreamEnd]
    }

    init(directory: URL) throws {
        self.directory = directory
        let session = id
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        writers = try Self.names.map {
            try FrameStreamWriter(directory: directory.appendingPathComponent($0), sessionID: session)
        }
    }

    func abort() { lock.withLock { failed = true } }

    /// One synchronous call per producer. Fail the group on storage failure or a concurrent write to one stream.
    func append(_ sample: CMSampleBuffer, stream: Int, at arrival: Double, effects: [String: Bool] = [:]) throws {
        try lock.withLock {
            guard !stopped, !failed, writers.indices.contains(stream), busy.insert(stream).inserted else {
                failed = true
                throw RecorderError.incomplete("Invalid or stopped recording stream.")
            }
        }
        defer { lock.withLock { _ = busy.remove(stream) } }
        do {
            guard let image = sample.imageBuffer, sample.presentationTimeStamp.isNumeric, arrival.isFinite else {
                throw RecorderError.incomplete("Missing image or timestamp.")
            }
            try writers[stream].append(
                image, time: sample.presentationTimeStamp, hostSeconds: arrival, effects: effects)
        } catch {
            abort()
            throw error
        }
    }

    /// The owner stops all producers before it closes the shared target log and the streams.
    func close(targetsSHA256: String = StreamEnd.noTargets) throws {
        try lock.withLock {
            guard !failed, !stopped, busy.isEmpty, writers.allSatisfy({ $0.frames > 0 }) else {
                failed = true
                throw RecorderError.incomplete("Missing, busy or failed stream.")
            }
            stopped = true
        }
        let ends = try writers.map { try $0.close(targetsSHA256: targetsSHA256) }
        let end = End(sessionID: id, streams: ends)
        let file = directory.appendingPathComponent(Self.file)
        let handle = try createRecordingFile(file)
        do {
            try handle.write(contentsOf: JSONEncoder().encode(end))
            try closeRecordingFile(handle)
        } catch {
            // A group whose end is not stored must not verify as complete.
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    @discardableResult
    static func verify(_ directory: URL, visit: (Int, StoredFrame, [Data]) throws -> Void = { _, _, _ in }) throws
        -> End
    {
        let handle = try FileHandle(forReadingFrom: directory.appendingPathComponent(file))
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 16385), data.count <= 16384 else {
            throw RecorderError.incomplete("Invalid session end.")
        }
        let end = try JSONDecoder().decode(End.self, from: data)
        guard end.streams.count == names.count, Set(end.streams.map(\.targetsSHA256)).count == 1 else {
            throw RecorderError.incomplete("Inconsistent session streams.")
        }
        for (index, name) in names.enumerated() {
            let reader = FrameStreamReader(directory: directory.appendingPathComponent(name))
            let result = try reader.verify { entry, planes in
                if let found = entry.end, found != end.streams[index] || found.sessionID != end.sessionID {
                    throw RecorderError.incomplete("Wrong stream or session.")
                }
                if let frame = entry.frame { try visit(index, frame, planes) }
            }
            guard result.frames > 0, result.failed == 0, result.dropped == 0 else {
                throw RecorderError.incomplete("Empty, damaged or dropped frames.")
            }
        }
        return end
    }
}
