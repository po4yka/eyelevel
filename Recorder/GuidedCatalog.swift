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

    static func checkDay(_ day: String, seconds: Double, now: Date = Date(), zone: TimeZone = .current) throws {
        let format = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        guard now.formatted(format) == day else {
            throw RecorderError.file("The day changed. Prepare a new session.")
        }
        guard now.addingTimeInterval(seconds).formatted(format) == day else {
            throw RecorderError.file("The recording would cross midnight. Shorten it or start tomorrow.")
        }
    }

    static func check(_ directory: URL, day: String, split: String, seconds: Double = 0) throws {
        try checkDay(day, seconds: seconds)
        if let assigned = try assignments(directory)[day], assigned != split {
            throw RecorderError.file("Today belongs to \(assigned). Choose that split or another day.")
        }
    }

    static func assignments(_ directory: URL) throws -> [String: String] {
        let parent = directory.deletingLastPathComponent()
        let root = directory.lastPathComponent == "gaze" && parent.lastPathComponent == "data" ? parent : directory
        var info = stat()
        guard lstat(root.path, &info) == 0 else {
            if errno == ENOENT { return [:] }
            throw RecorderError.file("Cannot read the session folder.")
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw RecorderError.file("Expected a session folder.") }
        var failure: Error?
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil,
                errorHandler: { _, error in
                    failure = error
                    return false
                })
        else { throw RecorderError.file("Cannot read the session folder.") }
        var result = [String: String]()
        let format = Date.ISO8601FormatStyle().year().month().day()
        for case let file as URL in files where file.lastPathComponent == "catalog.json" {
            try Task.checkCancellation()
            let rows: [Assignment]
            do {
                rows = try JSONDecoder().decode([Assignment].self, from: CameraMetadata.readFile(file, limit: 1 << 20))
            } catch {
                throw RecorderError.file("Cannot check split assignments in \(file.path). Repair the catalog first.")
            }
            for row in rows {
                guard row.day.count == 10, !row.day.hasPrefix("0000"), let date = try? format.parse(row.day),
                    date.formatted(format) == row.day,
                    ["train", "validation", "test", "evaluator", "auxiliary_only"].contains(row.split),
                    result[row.day] == nil || result[row.day] == row.split
                else { throw RecorderError.file("Invalid or conflicting split assignment in \(file.path).") }
                result[row.day] = row.split
            }
        }
        if let failure { throw failure }
        return result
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
        try publishRecordingFile(data, at: url)
    }
}
