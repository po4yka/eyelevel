import CryptoKit
import Foundation

/// One plane of a stored frame. The rows have no padding.
struct StoredPlane: Codable, Equatable {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    /// Position in `frames.bin`.
    let offset: UInt64
    /// `storedLength == rawLength` means that the plane is stored without compression.
    let storedLength: Int
    let rawLength: Int
}

struct StoredFrame: Codable, Equatable {
    let index: Int
    let presentationValue: Int64
    let presentationTimescale: Int32
    /// The host clock at the capture callback, in seconds.
    let hostSeconds: Double
    let pixelFormat: UInt32
    let planes: [StoredPlane]
    /// SHA-256 of the plane rows before compression. The bit-exact test compares it with the decoded data.
    let sha256: String
    /// The propagated attachments of the capture buffer, with the color keys.
    let attachments: [String: String]
    /// The state of the macOS video effects at this frame.
    let effects: [String: Bool]
}

/// A frame that the capture session did not give to the recorder.
struct DroppedFrame: Codable, Equatable {
    let presentationValue: Int64
    let presentationTimescale: Int32
    let reason: String
}

/// The last line of the index of a complete stream. A stream that stopped before its end does not have it.
struct StreamEnd: Codable, Equatable {
    let frames: Int
    let dropped: Int
    /// The size of `frames.bin`.
    let bytes: UInt64
    let sessionID: UUID
    let targetsSHA256: String
    let indexSHA256: String

    static let noTargets = "none"

    static func checksum(_ index: SHA256, sessionID: UUID, targetsSHA256: String) -> String {
        var hash = index
        hash.update(data: Data("\(sessionID.uuidString)\n\(targetsSHA256)\n".utf8))
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One line of `index.jsonl`: a frame or a dropped frame, in capture order, or the end record.
struct StreamEntry: Codable, Equatable {
    var frame: StoredFrame?
    var dropped: DroppedFrame?
    var end: StreamEnd?
}

enum RecorderError: LocalizedError {
    case unsupportedPixelFormat(UInt32)
    case incomplete(String)
    case file(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPixelFormat(let format): "The recorder does not store the pixel format \(format)."
        case .incomplete(let reason): reason
        case .file(let text): "The recording has a file error: \(text)."
        }
    }
}

/// Request owner access only. A removable file system can use permissions from the mount.
func createRecordingFile(_ url: URL) throws -> FileHandle {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else {
        throw RecorderError.file("cannot create \(url.lastPathComponent): \(String(cString: strerror(errno)))")
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

/// An end record must not reach the storage device before the content that it describes: flush, then close.
func closeRecordingFile(_ handle: FileHandle) throws {
    // F_FULLFSYNC also empties the cache of the drive. Not each file system has it.
    guard fcntl(handle.fileDescriptor, F_FULLFSYNC) == 0 || fsync(handle.fileDescriptor) == 0 else {
        throw RecorderError.file("cannot flush: \(String(cString: strerror(errno)))")
    }
    try handle.close()
}

/// Publish a complete private file. Only the collection program can replace a previous revision.
func publishRecordingFile(_ bytes: Data, at url: URL, replacing: Bool = false) throws {
    let temporary = url.deletingLastPathComponent().appendingPathComponent(".recording-\(UUID().uuidString)")
    let handle = try createRecordingFile(temporary)
    defer { try? FileManager.default.removeItem(at: temporary) }
    try handle.write(contentsOf: bytes)
    try closeRecordingFile(handle)
    if renamex_np(temporary.path, url.path, replacing ? 0 : UInt32(RENAME_EXCL)) == 0 { return }
    let error = errno
    guard !replacing, error == ENOTSUP || error == EOPNOTSUPP else {
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
    try writeExclusiveRecordingFile(bytes, at: url)
}

/// exFAT has no exclusive rename. Keep the no-overwrite guarantee even on that volume.
func writeExclusiveRecordingFile(_ bytes: Data, at url: URL) throws {
    let file = try createRecordingFile(url)
    do {
        try file.write(contentsOf: bytes)
        try closeRecordingFile(file)
    } catch {
        try? file.close()
        _ = unlink(url.path)
        throw error
    }
}
