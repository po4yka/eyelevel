import Foundation

struct LibrarySession: Identifiable {
    enum Status: String {
        case complete = "Complete"
        case partial = "Incomplete"
        case unknown = "No report"
        case invalid = "Needs review"
    }

    let id: URL
    let started, split, scenario, camera, lighting: String
    var status: Status
    let frames: Int?
    let missing: Int?
    let bytes: Int64
    let problem: String?
    var verificationFailure: String?
    var hasScreen = false
    var contribution: CollectionContribution?
    var duration: Double?
    var paused = false
    var verified = false
    var position: String?
    var placement: CameraPlacement?
    var distanceMM: Double?

    struct Filter {
        var text = ""
        var split = ""
        var scenario = ""
        var camera = ""
        var status = ""
        var oldestFirst = false

        func apply(_ sessions: [LibrarySession]) -> [LibrarySession] {
            let words = text.split(whereSeparator: \.isWhitespace)
            let matches = sessions.filter { item in
                let fields = [
                    item.started, item.split, item.scenario, item.camera, item.lighting, item.position ?? "",
                    item.id.lastPathComponent,
                ]
                return (split.isEmpty || item.split == split) && (scenario.isEmpty || item.scenario == scenario)
                    && (camera.isEmpty || item.camera == camera) && (status.isEmpty || item.status.rawValue == status)
                    && words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
                    }
            }
            return oldestFirst ? matches.reversed() : matches
        }
    }

    static func scan(_ root: URL) throws -> [Self] {
        let base = root.appendingPathComponent("gaze", isDirectory: true)
        _ = try RecordingLimits.directory(base.path)
        guard root.lastPathComponent == "data", base.resolvingSymlinksInPath().path == base.path,
            try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw RecorderError.file("Choose a data folder without symbolic links.") }
        guard FileManager.default.fileExists(atPath: base.path) else { return [] }
        let folders = try FileManager.default.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        var rows = [Self]()
        for child in folders {
            let folder = base.appendingPathComponent(child.lastPathComponent, isDirectory: true)
            try Task.checkCancellation()
            do {
                let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink == false else { continue }
                let detail = try SessionDetail.load(folder)
                rows.append(detail.row)
            } catch {
                rows.append(
                    Self(
                        id: folder, started: "", split: "", scenario: "", camera: "", lighting: "",
                        status: .invalid, frames: nil, missing: nil, bytes: 0, problem: error.localizedDescription))
            }
        }
        return rows.sorted { ($0.started, $0.id.path) > ($1.started, $1.id.path) }
    }
}

struct SessionDetail {
    let folder, stream: URL
    let metadata: CameraMetadata
    let display: TargetSession
    let plan: RecordingScenario?
    let report: RecordingReport?
    let split: String
    let bytes: Int64
    let issue: String?

    var row: LibrarySession {
        let status: LibrarySession.Status
        if issue != nil {
            status = .invalid
        } else if let report {
            status = report.missing.isEmpty ? .complete : .partial
        } else {
            status = .unknown
        }
        return LibrarySession(
            id: folder, started: metadata.started, split: split,
            scenario: plan?.name.rawValue ?? "fixations", camera: metadata.mode.cameraKey,
            lighting: metadata.lighting ?? "", status: status, frames: report?.frames,
            missing: report?.missing.count, bytes: bytes, problem: issue, hasScreen: metadata.screen != nil,
            contribution: CollectionContribution(self), duration: report?.duration,
            paused: metadata.remainingSeconds != nil && status == .partial, position: metadata.position,
            placement: metadata.placement, distanceMM: metadata.distanceMM)
    }

    static func load(_ folder: URL) throws -> Self {
        guard folder.resolvingSymlinksInPath().path == folder.path else {
            throw RecorderError.file("Unsafe session folder")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let catalog = folder.appendingPathComponent("catalog.json")
        let entries = try decoder.decode([Entry].self, from: CameraMetadata.readFile(catalog))
        guard entries.count == 1, let entry = entries.first else { throw RecorderError.file("Expected one camera.") }
        let parts = entry.path.components(separatedBy: "/")
        guard parts.count == 2, parts.allSatisfy({ !["", ".", ".."].contains($0) }) else {
            throw RecorderError.file("Invalid stream path.")
        }
        let stream = folder.appendingPathComponent(entry.path, isDirectory: true)
        let session = stream.deletingLastPathComponent()
        var frames = try regular(stream, FrameStreamWriter.framesFile)
        _ = try regular(stream, FrameStreamWriter.indexFile)
        _ = try regular(session, TargetLog.file)
        let metadata = try JSONDecoder().decode(
            CameraMetadata.self,
            from: CameraMetadata.readFile(stream.appendingPathComponent(CameraMetadata.file)))
        for track in metadata.audio ?? [] { frames += try regular(stream, track.source.filename) }
        if metadata.screen != nil {
            let display = stream.appendingPathComponent(ScreenTrack.folder)
            _ = try regular(display, FrameStreamWriter.indexFile)
            frames += try regular(display, FrameStreamWriter.framesFile)
        }
        let header = try TargetLog.read(directory: session).session
        try entry.check(metadata, header: header)
        let result = snapshot(folder, session: session, header: header, entry: entry)
        return Self(
            folder: folder, stream: stream, metadata: metadata, display: header, plan: header.scenario,
            report: result.0,
            split: entry.split, bytes: frames, issue: result.1)
    }

    private static func regular(_ parent: URL, _ name: String) throws -> Int64 {
        let url = parent.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().path == url.path else { throw RecorderError.file("Unsafe stream path.") }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
            throw RecorderError.file("Missing or empty \(name).")
        }
        return Int64(size)
    }

    private static func snapshot(_ folder: URL, session: URL, header: TargetSession, entry: Entry)
        -> (RecordingReport?, String?)
    {
        guard let plan = header.scenario else { return (nil, nil) }
        for parent in [folder, session] {
            let path = parent.appendingPathComponent(RecordingReport.filename)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            do {
                _ = try regular(parent, RecordingReport.filename)
                let report = try RecordingReport.read(
                    parent, plan: plan, cameraKey: entry.cameraKey, direct: parent == session)
                guard
                    parent.appendingPathComponent(report.stream).path == folder.appendingPathComponent(entry.path).path,
                    report.sessionID == header.sessionID, report.usable, report.duration > 0
                else { throw RecorderError.file("Report does not match the catalog.") }
                return (report, nil)
            } catch { return (nil, "Cannot use the recording report. " + error.localizedDescription) }
        }
        return (nil, nil)
    }

    func verify() throws -> (detail: Self, message: String) {
        let current = try Self.load(folder)
        guard current.stream == stream, current.metadata.sessionID == metadata.sessionID else {
            throw RecorderError.file("Session changed. Refresh the library.")
        }
        if let issue = current.issue { throw RecorderError.file(issue) }
        let result: FrameStreamReader.Report
        if let report = current.report {
            result = try report.check(stream)
        } else {
            result = try FrameStreamReader(directory: stream).verify { _, _ in try Task.checkCancellation() }
        }
        guard result.usable, result.metadata?.sessionID == metadata.sessionID else {
            throw RecorderError.file("Capture failed verification.")
        }
        return (current, "Verified \(result.frames) frames. " + result.captureReport)
    }

    private struct Entry: Decodable {
        let path, day, split, cameraKey, mode: String
        let intent: String?
        let plannedTargets, fps: Int

        func check(_ metadata: CameraMetadata, header: TargetSession) throws {
            guard metadata.version == 1, !metadata.synthetic, metadata.hostClock,
                metadata.sessionID == header.sessionID,
                metadata.started.hasPrefix(day + "T"), metadata.mode.cameraKey == cameraKey,
                metadata.mode.configuration == mode, metadata.plannedTargets == plannedTargets, fps == 30,
                header.scenario?.name.rawValue == intent, header.scenario?.split == split || header.scenario == nil,
                header.scenario?.steps.count == plannedTargets || header.scenario == nil
            else { throw RecorderError.file("Catalog, camera and target log disagree.") }
        }
    }
}
