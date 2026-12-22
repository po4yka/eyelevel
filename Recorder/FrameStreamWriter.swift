import Compression
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import os

/// Copy the visible rows before the capture system can reuse its buffer.
struct RecordingFrame: Sendable {
    let rows: [PlaneRows]
    let format: UInt32
    let attachments: [String: String]
    let time: CMTime
    let arrival: Double
    let effects: [String: Bool]

    init(_ buffer: CVPixelBuffer, time: CMTime, arrival: Double, effects: [String: Bool]) throws {
        rows = try PlaneRows.copy(buffer)
        format = CVPixelBufferGetPixelFormatType(buffer)
        let values = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any] ?? [:]
        attachments = values.mapValues { "\($0)" }
        self.time = time
        self.arrival = arrival
        self.effects = effects
    }
}

/// No reference to the source rows crosses the boundary to the removable disk queue.
struct EncodedRecordingFrame: Sendable {
    struct Plane: Sendable {
        let width, height, bytesPerRow, rawLength: Int
        let bytes: Data
    }
    let planes: [Plane]
    let time: CMTime
    let arrival: Double
    let format: UInt32
    let sha256: String
    let attachments: [String: String]
    let effects: [String: Bool]
    var size: Int { planes.reduce(0) { $0 + $1.bytes.count } }
}

/// One serial queue owns the scratch buffer.
final class FrameCompressor {
    private var packed: [UInt8] = []

    func encode(_ input: RecordingFrame) -> EncodedRecordingFrame {
        var hash = SHA256()
        let planes = input.rows.map { plane in
            hash.update(data: plane.bytes)
            return EncodedRecordingFrame.Plane(
                width: plane.width, height: plane.height, bytesPerRow: plane.bytesPerRow,
                rawLength: plane.bytes.count, bytes: compress(plane.bytes))
        }
        return EncodedRecordingFrame(
            planes: planes, time: input.time, arrival: input.arrival, format: input.format,
            sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
            attachments: input.attachments, effects: input.effects)
    }

    /// LZFSE, or the bytes without a change when compression does not make them smaller.
    private func compress(_ bytes: [UInt8]) -> Data {
        guard bytes.count > 1 else { return Data(bytes) }
        if packed.count < bytes.count { packed = [UInt8](repeating: 0, count: bytes.count) }
        let count = compression_encode_buffer(&packed, bytes.count - 1, bytes, bytes.count, nil, COMPRESSION_LZFSE)
        return count > 0 ? Data(packed[0..<count]) : Data(bytes)
    }
}

/// Each lane owns one compressor. The sink reserves the raw frame until it takes the result in order.
final class RecordingEncoderLane: @unchecked Sendable {
    private let queue = DispatchQueue(label: "eyelevel.encode", qos: .userInitiated)
    private let compressor = FrameCompressor()

    func submit(_ input: RecordingFrame) -> @Sendable () throws -> EncodedRecordingFrame {
        let ready = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<EncodedRecordingFrame?>(initialState: nil)
        queue.async { [self] in
            let frame = compressor.encode(input)
            result.withLock { $0 = frame }
            ready.signal()
        }
        return {
            ready.wait()
            guard let frame = result.withLock({ $0 }) else {
                throw RecorderError.incomplete("Missing compressed frame.")
            }
            return frame
        }
    }

    func drain() { queue.sync {} }
}

/// Writes the frames of one camera stream without loss (DATA_AND_TRAINING.md section 2).
/// `frames.bin` has the planes, each with LZFSE or without compression. `index.jsonl` has one line for each frame and each dropped frame.
/// One serial writer owns the files until it drains and closes.
final class FrameStreamWriter {
    static let framesFile = "frames.bin"
    static let indexFile = "index.jsonl"

    let sessionID: UUID
    private(set) var frames = 0
    private(set) var dropped = 0
    private(set) var rawBytes = 0
    private(set) var storedBytes = 0

    private let directory: URL
    private var first: StoredFrame?
    private(set) var lastTime: CMTime?
    private(set) var quality = RecordingQuality()
    private let data: FileHandle
    private let index: FileHandle
    private let encoder = JSONEncoder()
    private var indexHash = SHA256()
    private var offset: UInt64 = 0
    private let compressor = FrameCompressor()
    private var syncedBytes = 0

    init(directory: URL, sessionID: UUID = UUID()) throws {
        self.directory = directory
        self.sessionID = sessionID
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        index = try createRecordingFile(directory.appendingPathComponent(Self.indexFile))
        data = try createRecordingFile(directory.appendingPathComponent(Self.framesFile))
        encoder.outputFormatting = .sortedKeys
    }

    func append(_ buffer: CVPixelBuffer, time: CMTime, hostSeconds: Double, effects: [String: Bool]) throws {
        try append(RecordingFrame(buffer, time: time, arrival: hostSeconds, effects: effects))
    }

    @discardableResult func append(_ input: RecordingFrame) throws -> StoredFrame {
        try append(compressor.encode(input))
    }

    func append(_ input: EncodedRecordingFrame) throws -> StoredFrame {
        var planes: [StoredPlane] = []
        for plane in input.planes {
            try data.write(contentsOf: plane.bytes)
            planes.append(
                StoredPlane(
                    width: plane.width, height: plane.height, bytesPerRow: plane.bytesPerRow, offset: offset,
                    storedLength: plane.bytes.count, rawLength: plane.rawLength))
            offset += UInt64(plane.bytes.count)
            rawBytes += plane.rawLength
            storedBytes += plane.bytes.count
        }
        let frame = StoredFrame(
            index: frames, presentationValue: input.time.value, presentationTimescale: input.time.timescale,
            hostSeconds: input.arrival, pixelFormat: input.format, planes: planes,
            sha256: input.sha256, attachments: input.attachments, effects: input.effects)
        try write(StreamEntry(frame: frame))
        if first == nil { first = frame }
        lastTime = input.time
        quality.observe(frame)
        frames += 1
        return frame
    }

    /// The recorder reports each dropped frame.
    func appendDrop(time: CMTime, reason: String) throws {
        let drop = DroppedFrame(presentationValue: time.value, presentationTimescale: time.timescale, reason: reason)
        try write(StreamEntry(dropped: drop))
        dropped += 1
    }

    /// Bound dirty data between recovery markers on a removable volume.
    func flushBatch() throws {
        if storedBytes - syncedBytes >= 16 << 20 {
            try data.synchronize()
            syncedBytes = storedBytes
        }
    }

    /// A recovery boundary is outside the index. It cannot complete the recording.
    func checkpoint(in directory: URL) throws {
        try data.synchronize()
        try index.synchronize()
        syncedBytes = storedBytes
        let marker = "incomplete"
        let digest = StreamEnd.checksum(indexHash, sessionID: sessionID, targetsSHA256: marker)
        let prefix = StreamEnd(
            frames: frames, dropped: dropped, bytes: offset, sessionID: sessionID,
            targetsSHA256: marker, indexSHA256: digest)
        let path = directory.appendingPathComponent("prefix-\(frames).json")
        let file = try createRecordingFile(path)
        try file.write(contentsOf: encoder.encode(prefix))
        try file.synchronize()
        try file.close()
    }

    /// Close both descriptors after a failure. Never append an end record during cleanup.
    func abort() {
        try? index.close()
        try? data.close()
    }

    /// Writes the end record. Call it only after a recording without an error.
    @discardableResult
    func close(targetsSHA256: String = StreamEnd.noTargets, context: RecordingContext? = nil) throws -> StreamEnd {
        try closeRecordingFile(data)
        if let context, let first {
            let metadata = CameraMetadata(context, session: sessionID, first: first, quality: quality, count: frames)
            try metadata.validate(session: sessionID, first: first, targets: targetsSHA256 != StreamEnd.noTargets)
            if let tracks = metadata.audio {
                try RecordingAudio.checkTiming(tracks, first: first.pts, last: lastTime)
            }
            let bytes = try encoder.encode(metadata)
            guard bytes.count <= 65536 else { throw RecorderError.file("camera metadata too large") }
            let file = try createRecordingFile(directory.appendingPathComponent(CameraMetadata.file))
            try file.write(contentsOf: bytes)
            try closeRecordingFile(file)
            indexHash.update(data: bytes)
        }
        let digest = StreamEnd.checksum(indexHash, sessionID: sessionID, targetsSHA256: targetsSHA256)
        let end = StreamEnd(
            frames: frames, dropped: dropped, bytes: offset, sessionID: sessionID,
            targetsSHA256: targetsSHA256, indexSHA256: digest)
        let complete = try index.offset()
        do {
            try write(StreamEntry(end: end))
            try closeRecordingFile(index)
        } catch {
            // A stream whose flush failed must not verify as complete.
            try? index.truncate(atOffset: complete)
            throw error
        }
        return end
    }

    private func write(_ entry: StreamEntry) throws {
        var line = try encoder.encode(entry)
        guard line.count <= RecordingLines.limit else { throw RecorderError.file("index line too long") }
        line.append(0x0A)
        if entry.end == nil { indexHash.update(data: line) }
        try index.write(contentsOf: line)
    }
}

/// The rows of each plane of a pixel buffer, without the padding of the buffer.
struct PlaneRows {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let bytes: [UInt8]

    static func sampleBytes(_ format: UInt32) throws -> Int {
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return 1
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: return 2
        default: throw RecorderError.unsupportedPixelFormat(format)
        }
    }

    static func copy(_ buffer: CVPixelBuffer) throws -> [PlaneRows] {
        let sampleBytes = try sampleBytes(CVPixelBufferGetPixelFormatType(buffer))
        guard (1...8192).contains(CVPixelBufferGetWidth(buffer)), (1...8192).contains(CVPixelBufferGetHeight(buffer)),
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { throw RecorderError.file("invalid frame dimensions or buffer lock") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return try (0..<2).map { plane in
            let width = CVPixelBufferGetWidthOfPlane(buffer, plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let rowBytes = width * sampleBytes * (plane == 0 ? 1 : 2)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane), stride >= rowBytes else {
                throw RecorderError.file("no base address of plane \(plane)")
            }
            var bytes = [UInt8](repeating: 0, count: rowBytes * height)
            bytes.withUnsafeMutableBytes { target in
                for row in 0..<height {
                    target.baseAddress?.advanced(by: row * rowBytes)
                        .copyMemory(from: base.advanced(by: row * stride), byteCount: rowBytes)
                }
            }
            return PlaneRows(width: width, height: height, bytesPerRow: rowBytes, bytes: bytes)
        }
    }
}
