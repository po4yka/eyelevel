import Foundation

/// Store only the generated report ID. Never follow a path from a recording.
enum ScreenReport {
    private static func link(_ root: URL, _ session: UUID) -> URL {
        root.appendingPathComponent("screen-gaze-\(session.uuidString).json")
    }

    @concurrent static func remember(_ report: AccuracyReport, output: URL, sessions: [LibrarySession]) async throws {
        guard !report.instrument, !report.studyInputs.isEmpty, sessions.contains(where: \.hasScreen) else { return }
        let cameras = try sessions.filter(\.hasScreen).map { try SessionDetail.load($0.id).metadata }
        try save(report, output: output, cameras: cameras)
    }

    static func save(_ report: AccuracyReport, output: URL, cameras: [CameraMetadata]) throws {
        let root = output.deletingLastPathComponent()
        let name = output.deletingPathExtension().lastPathComponent
        guard root.lastPathComponent == "data", name.hasPrefix("accuracy-"),
            let id = UUID(uuidString: String(name.dropFirst("accuracy-".count))),
            output.lastPathComponent == "accuracy-\(id.uuidString).json",
            try RecordingLimits.directory(root.path).path == root.path
        else { throw LocalFailure("Cannot link the generated report outside the data folder.") }
        try PlayerFiles.regular(output)
        let ids = Set(report.studyInputs.compactMap { UUID(uuidString: $0.session) })
        for metadata in cameras {
            guard metadata.screen != nil, ids.contains(metadata.sessionID), metadata.mode.cameraKey == report.camera
            else {
                continue
            }
            try JSONEncoder().encode(id).write(to: link(root, metadata.sessionID), options: .atomic)
        }
    }

    @concurrent static func lookup(stream: URL, session: UUID) async throws -> AccuracyReport? {
        var root = stream
        while root.lastPathComponent != "data" {
            guard root.pathComponents.count > 1 else { return nil }
            root.deleteLastPathComponent()
        }
        let file = link(root, session)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        try PlayerFiles.regular(file)
        let id = try JSONDecoder().decode(UUID.self, from: CameraMetadata.readFile(file))
        let url = root.appendingPathComponent("accuracy-\(id.uuidString).json")
        try PlayerFiles.regular(url)
        guard case .accuracy(let report) = try await WorkspaceReport.read(url) else {
            throw LocalFailure("Invalid linked Accuracy report.")
        }
        return report
    }
}
