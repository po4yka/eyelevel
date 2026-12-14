import Compression
import CryptoKit
import Foundation

/// Reads a camera stream that `FrameStreamWriter` made, and runs the bit-exact test.
struct FrameStreamReader {
    let entries: [StreamEntry]
    private let data: FileHandle

    var frames: [StoredFrame] { entries.compactMap(\.frame) }

    init(directory: URL) throws {
        let index = try Data(contentsOf: directory.appendingPathComponent(FrameStreamWriter.indexFile))
        let decoder = JSONDecoder()
        entries = try index.split(separator: 0x0A).map { try decoder.decode(StreamEntry.self, from: $0) }
        data = try FileHandle(forReadingFrom: directory.appendingPathComponent(FrameStreamWriter.framesFile))
    }

    /// The rows of each plane, as the capture buffer had them.
    func planes(of frame: StoredFrame) throws -> [Data] {
        try frame.planes.map { plane in
            try data.seek(toOffset: plane.offset)
            guard let stored = try data.read(upToCount: plane.storedLength), stored.count == plane.storedLength else {
                throw RecorderError.file("frame \(frame.index) is not complete")
            }
            if plane.storedLength == plane.rawLength { return stored }
            var raw = Data(count: plane.rawLength)
            let count = raw.withUnsafeMutableBytes { target in
                stored.withUnsafeBytes { source in
                    compression_decode_buffer(
                        target.bindMemory(to: UInt8.self).baseAddress.unsafelyUnwrapped, plane.rawLength,
                        source.bindMemory(to: UInt8.self).baseAddress.unsafelyUnwrapped, stored.count, nil,
                        COMPRESSION_LZFSE)
                }
            }
            guard count == plane.rawLength else { throw RecorderError.file("frame \(frame.index) does not decode") }
            return raw
        }
    }

    /// The faults of the stream structure. A stream that stopped before its end, or that lost a line, has one.
    func structureFaults() -> [String] {
        guard let end = entries.last?.end, !entries.dropLast().contains(where: { $0.end != nil }) else {
            return ["the index does not end with one end record"]
        }
        var faults: [String] = []
        if frames.map(\.index) != Array(0..<end.frames) {
            faults.append("the frame indexes are not 0 to \(end.frames - 1)")
        }
        let dropped = entries.filter { $0.dropped != nil }.count
        if dropped != end.dropped { faults.append("\(dropped) dropped frames, the end record has \(end.dropped)") }
        let size = (try? data.seekToEnd()) ?? 0
        if size != end.bytes { faults.append("frames.bin has \(size) bytes, the end record has \(end.bytes)") }
        return faults
    }

    /// The bit-exact test: the indexes of the frames whose decoded data does not have the hash of the captured data.
    func framesThatFailVerification() -> [Int] {
        frames.filter { frame in
            guard let planes = try? planes(of: frame) else { return true }
            var hash = SHA256()
            for plane in planes { hash.update(data: plane) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined() != frame.sha256
        }
        .map(\.index)
    }
}
