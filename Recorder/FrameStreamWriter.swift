import Compression
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation

/// Writes the frames of one camera stream without loss (DATA_AND_TRAINING.md section 2).
/// `frames.bin` has the planes, each with LZFSE or without compression. `index.jsonl` has one line for each frame and each dropped frame.
/// One queue calls it. A slow disk delays the capture callback, and the capture session then reports dropped frames.
final class FrameStreamWriter {
    static let framesFile = "frames.bin"
    static let indexFile = "index.jsonl"

    let sessionID: UUID
    private(set) var frames = 0
    private(set) var dropped = 0
    private(set) var rawBytes = 0
    private(set) var storedBytes = 0

    private let data: FileHandle
    private let index: FileHandle
    private let encoder = JSONEncoder()
    private var indexHash = SHA256()
    private var offset: UInt64 = 0
    private var packed: [UInt8] = []

    init(directory: URL, sessionID: UUID = UUID()) throws {
        self.sessionID = sessionID
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        index = try createRecordingFile(directory.appendingPathComponent(Self.indexFile))
        data = try createRecordingFile(directory.appendingPathComponent(Self.framesFile))
        encoder.outputFormatting = .sortedKeys
    }

    func append(_ buffer: CVPixelBuffer, time: CMTime, hostSeconds: Double, effects: [String: Bool]) throws {
        let rows = try PlaneRows.copy(buffer)
        var planes: [StoredPlane] = []
        var hash = SHA256()
        for plane in rows {
            hash.update(data: plane.bytes)
            let stored = compress(plane.bytes)
            try data.write(contentsOf: stored)
            planes.append(
                StoredPlane(
                    width: plane.width, height: plane.height, bytesPerRow: plane.bytesPerRow, offset: offset,
                    storedLength: stored.count, rawLength: plane.bytes.count))
            offset += UInt64(stored.count)
            rawBytes += plane.bytes.count
            storedBytes += stored.count
        }
        let attachments = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any] ?? [:]
        let frame = StoredFrame(
            index: frames, presentationValue: time.value, presentationTimescale: time.timescale,
            hostSeconds: hostSeconds, pixelFormat: CVPixelBufferGetPixelFormatType(buffer), planes: planes,
            sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
            attachments: attachments.mapValues { "\($0)" }, effects: effects)
        try write(StreamEntry(frame: frame))
        frames += 1
    }

    /// The recorder reports each dropped frame.
    func appendDrop(time: CMTime, reason: String) throws {
        let drop = DroppedFrame(presentationValue: time.value, presentationTimescale: time.timescale, reason: reason)
        try write(StreamEntry(dropped: drop))
        dropped += 1
    }

    /// Writes the end record. Call it only after a recording without an error.
    @discardableResult
    func close(targetsSHA256: String = StreamEnd.noTargets) throws -> StreamEnd {
        try data.close()
        let digest = StreamEnd.checksum(indexHash, sessionID: sessionID, targetsSHA256: targetsSHA256)
        let end = StreamEnd(
            frames: frames, dropped: dropped, bytes: offset, sessionID: sessionID,
            targetsSHA256: targetsSHA256, indexSHA256: digest)
        try write(StreamEntry(end: end))
        try index.close()
        return end
    }

    private func write(_ entry: StreamEntry) throws {
        var line = try encoder.encode(entry)
        guard line.count <= RecordingLines.limit else { throw RecorderError.file("index line too long") }
        line.append(0x0A)
        if entry.end == nil { indexHash.update(data: line) }
        try index.write(contentsOf: line)
    }

    /// LZFSE, or the bytes without a change when compression does not make them smaller.
    private func compress(_ bytes: [UInt8]) -> Data {
        guard bytes.count > 1 else { return Data(bytes) }
        if packed.count < bytes.count { packed = [UInt8](repeating: 0, count: bytes.count) }
        let count = compression_encode_buffer(&packed, bytes.count - 1, bytes, bytes.count, nil, COMPRESSION_LZFSE)
        return count > 0 ? Data(packed[0..<count]) : Data(bytes)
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
