import Foundation

/// A private local socket pair. No listening port, paths on disk or image payloads.
struct QualityChannel: Sendable {
    static let key = "EYELEVEL_QUALITY_CHANNEL"
    let handle: FileHandle
    private static let limit = 2048

    struct Request: Codable, Sendable {
        let session: String
        let stream: String
        let frame: StoredFrame

        init(directory: URL, frame: StoredFrame) {
            session = directory.deletingLastPathComponent().lastPathComponent
            stream = directory.lastPathComponent
            self.frame = StoredFrame(
                index: frame.index, presentationValue: frame.presentationValue,
                presentationTimescale: frame.presentationTimescale, hostSeconds: frame.hostSeconds,
                pixelFormat: frame.pixelFormat, planes: frame.planes, sha256: frame.sha256, attachments: [:],
                effects: [:])
        }
    }

    struct Reply: Codable, Sendable {
        let index: Int
        let check: LiveEyeCheck
        var brightness: UInt8?
    }

    static func pair() throws -> (host: Self, recorder: Self) {
        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
            throw RecorderError.file("Cannot open the local quality channel.")
        }
        return (
            Self(handle: FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)),
            Self(handle: FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true))
        )
    }

    static func inherited() -> Self? {
        guard ProcessInfo.processInfo.environment[key] == "1" else { return nil }
        var address = sockaddr()
        var size = socklen_t(MemoryLayout<sockaddr>.size)
        guard getpeername(STDIN_FILENO, &address, &size) == 0, address.sa_family == AF_UNIX else { return nil }
        return Self(handle: .standardInput)
    }

    func write<T: Encodable>(_ message: T) -> Bool {
        guard let data = try? JSONEncoder().encode(message), data.count <= Self.limit else { return false }
        return data.withUnsafeBytes {
            send(handle.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) == $0.count
        }
    }

    func read<T: Decodable>(_ type: T.Type) -> T? {
        var bytes = [UInt8](repeating: 0, count: Self.limit + 1)
        let count = recv(handle.fileDescriptor, &bytes, Self.limit + 1, MSG_DONTWAIT)
        guard count > 0, count <= Self.limit else { return nil }
        return try? JSONDecoder().decode(type, from: Data(bytes.prefix(count)))
    }
}
