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
        try check(folder.deletingLastPathComponent(), day: day, split: scenario.split)
        let entry = Entry(
            path: session.lastPathComponent + "/" + stream.lastPathComponent,
            day: day, split: scenario.split, intent: scenario.name.rawValue, fps: 30,
            cameraKey: metadata.mode.cameraKey, mode: metadata.mode.configuration, plannedTargets: scenario.steps.count)
        try write(entry, folder: folder)
    }

    static func write(_ entry: Entry, folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode([entry])
        let url = folder.appendingPathComponent("catalog.json")
        try data.write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
