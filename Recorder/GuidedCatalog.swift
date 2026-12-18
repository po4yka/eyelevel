import Foundation

/// One private launcher folder contains the dated recorder directory and its catalog.
enum GuidedCatalog {
    struct Assignment: Decodable {
        let day, split: String
    }

    struct Entry: Codable {
        let path, day, split, intent: String
        let fps: Int
        let cameraKey, mode: String
        let plannedTargets: Int
    }

    static var today: String {
        Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    static func check(_ root: URL, day: String, split: String) throws {
        guard day == today else { throw RecorderError.file("The day changed. Prepare a new session.") }
        var failure: Error?
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil,
                errorHandler: { _, error in
                    failure = error
                    return false
                })
        else { throw RecorderError.file("Cannot read the session folder.") }
        for case let file as URL in files where file.lastPathComponent == "catalog.json" {
            let rows = try JSONDecoder().decode([Assignment].self, from: CameraMetadata.readFile(file))
            if let conflict = rows.first(where: { $0.day == day && $0.split != split }) {
                throw RecorderError.file("Today belongs to \(conflict.split). Choose that split or another day.")
            }
        }
        if let failure { throw failure }
    }

    static func finish(_ report: FrameStreamReader.Report, stream: URL, scenario: RecordingScenario, day: String) throws
    {
        guard report.usable, let metadata = report.metadata, !metadata.synthetic, metadata.hostClock,
            metadata.started.hasPrefix(day + "T"), metadata.plannedTargets == scenario.steps.count,
            report.events != nil, day == today
        else { throw RecorderError.file("Cannot catalog this recording. Check the date, capture and target log.") }
        let session = stream.deletingLastPathComponent()
        let folder = session.deletingLastPathComponent()
        let entry = Entry(
            path: session.lastPathComponent + "/" + stream.lastPathComponent,
            day: day, split: scenario.split, intent: scenario.name.rawValue, fps: 30,
            cameraKey: metadata.mode.cameraKey, mode: metadata.mode.configuration, plannedTargets: scenario.steps.count)
        try write(entry, folder: folder)
    }

    static func write(_ entry: Entry, folder: URL) throws {
        // Python takes the same lock on the gaze directory before publishing a catalog.
        let root = folder.deletingLastPathComponent()
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecorderError.file("Cannot open the catalog directory.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw RecorderError.file("Cannot lock the catalog directory.") }
        try check(root, day: entry.day, split: entry.split)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode([entry])
        let url = folder.appendingPathComponent("catalog.json")
        let temporary = folder.appendingPathComponent(".catalog-\(UUID().uuidString)")
        let file = try createRecordingFile(temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try file.write(contentsOf: data)
        try closeRecordingFile(file)
        guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
