import Foundation

/// Saved choices are templates. Recordings and programs own independent copies.
struct PlacementLibrary: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        let camera: String
        let label: String
        let placement: CameraPlacement
    }

    var entries: [Entry] = []

    private func validate() throws {
        guard entries.count <= 100, Set(entries.map(\.id)).count == entries.count,
            entries.allSatisfy({
                $0.camera.count == 64 && $0.camera.allSatisfy(\.isHexDigit) && $0.placement.valid(for: $0.label)
            })
        else { throw RecorderError.file("Invalid camera placement library.") }
    }

    private static func file(_ root: URL) throws -> URL {
        guard root.lastPathComponent == "data", try RecordingLimits.directory(root.path).path == root.path else {
            throw RecorderError.file("Choose a local data folder without links.")
        }
        return root.appendingPathComponent("placements.json")
    }

    static func load(_ root: URL) throws -> Self {
        let file = try file(root)
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        let library = try JSONDecoder().decode(Self.self, from: CameraMetadata.readFile(file))
        try library.validate()
        return library
    }

    func save(_ root: URL, replacing original: Self) throws {
        try validate()
        guard try Self.load(root) == original else {
            throw RecorderError.file("Camera placements changed. Reopen the editor.")
        }
        let file = try Self.file(root)
        let data = try JSONEncoder().encode(self)
        guard data.count <= 65536 else { throw RecorderError.file("Camera placement library is full.") }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
