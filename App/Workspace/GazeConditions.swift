import Foundation

/// A comparison in the same rendered image space as the recorder.
struct GazeLight: Sendable, Equatable {
    let face, scene, horizontal, vertical, tint: Double

    init?(_ report: LightingReport) {
        guard let face = report[.face], face.count >= 5,
            let scene = report[.scene], face.count >= scene.count - face.count,
            let horizontal = report[.horizontal], let vertical = report[.vertical],
            let tint = report[.redMinusBlue], horizontal.count == face.count, vertical.count == face.count,
            tint.count == scene.count
        else { return nil }
        self.face = face.mean
        self.scene = scene.mean
        self.horizontal = horizontal.mean
        self.vertical = vertical.mean
        self.tint = tint.mean
    }

    init?(_ sample: LightingSample) {
        guard let face = sample.values[.face], let scene = sample.values[.scene],
            let horizontal = sample.values[.horizontal], let vertical = sample.values[.vertical],
            let tint = sample.values[.redMinusBlue]
        else { return nil }
        self.face = face
        self.scene = scene
        self.horizontal = horizontal
        self.vertical = vertical
        self.tint = tint
    }

    func distance(to other: Self) -> Double {
        let differences = [
            (face - other.face) / 36, (scene - other.scene) / 52, (horizontal - other.horizontal) / 40,
            (vertical - other.vertical) / 40, (tint - other.tint) / 48,
        ]
        return sqrt(differences.reduce(0) { $0 + $1 * $1 })
    }
}

struct GazeCandidate: Sendable {
    let profile: GazeProfile
    let light: GazeLight
    let label: String
}

/// Select once before the first estimate. Do not train or change a map during tracking.
struct GazeSelection {
    struct Result: Sendable {
        var selected: GazeCandidate?
        var issue: String?
    }

    private var history = [GazeLight]()
    private var locked: GazeCandidate?
    private var previous: Double?

    mutating func update(_ light: GazeLight?, at time: Double, candidates: [GazeCandidate]) -> Result {
        if let previous, time <= previous || time - previous > 0.5 { history.removeAll() }
        previous = time
        guard let light, time.isFinite else {
            history.removeAll()
            return Result(selected: locked, issue: "Show one face to measure lighting.")
        }
        if history.count == 5 { history.removeFirst() }
        history.append(light)
        guard history.count == 5 else { return Result(selected: locked, issue: "Matching lighting…") }
        if let locked {
            return Result(
                selected: locked,
                issue: score(locked) > 1.25 ? "Lighting changed. Restore it or restart tracking." : nil)
        }
        let best = nearest(candidates)
        guard let best, best.1 <= 1 else {
            return Result(issue: "No matching lighting. Adjust the light or calibrate again.")
        }
        locked = best.0
        return Result(selected: best.0)
    }

    private func nearest(_ candidates: [GazeCandidate]) -> (GazeCandidate, Double)? {
        candidates.lazy.map { ($0, self.score($0)) }.min { $0.1 < $1.1 }
    }

    private func score(_ candidate: GazeCandidate) -> Double {
        history.map { $0.distance(to: candidate.light) }.sorted()[2]
    }
}

extension LibrarySession {
    var gazeSetup: String {
        var parts = [position ?? "—"]
        if let placement {
            parts.append(
                AppText.format("Yaw %.1f° · Pitch %.1f° · Roll %.1f°", placement.yaw, placement.pitch, placement.roll))
            parts.append(AppText.format("XYZ %.1f / %.1f / %.1f mm", placement.x, placement.y, placement.z))
        }
        if let distanceMM { parts.append(AppText.format("Distance %.1f mm", distanceMM)) }
        if !lighting.isEmpty { parts.append(lighting) }
        return parts.joined(separator: " · ")
    }

    func matchesDraft(_ draft: RecordingSetup) -> Bool {
        guard !draft.cameraID.isEmpty, camera == CameraModeKey.key(draft.cameraID),
            position == draft.position, placement == draft.placement
        else { return false }
        if draft.distance.isEmpty { return distanceMM == nil }
        guard let distance = Double(draft.distance) else { return false }
        return distanceMM == distance
    }

    func matchesSetup(_ anchor: Self) -> Bool {
        canFit(instrument: false) && anchor.canFit(instrument: false)
            && camera == anchor.camera && position == anchor.position && placement == anchor.placement
            && distanceMM == anchor.distanceMM && (scenario == "head") == (anchor.scenario == "head")
            && position?.isEmpty == false
    }
}

struct GazeCatalog: Sendable {
    struct Entry: Identifiable, Sendable {
        let fit: LibrarySession
        let saved: GazeCalibration.Saved
        let light: GazeLight
        let setup: Data
        var id: URL { saved.url }
    }

    private struct Header: Decodable { let session: UUID }

    static func light(_ detail: SessionDetail) throws -> GazeLight {
        guard detail.row.canFit(instrument: false), let report = detail.report,
            let light = try GazeLight(LightingReport.read(for: report, in: detail.folder))
        else { throw LocalFailure("Insufficient lighting samples.") }
        return light
    }

    @concurrent static func scan(root: URL, rows: [LibrarySession]) async throws -> [Entry] {
        guard root.isFileURL, root.lastPathComponent == "data",
            try RecordingLimits.directory(root.path).path == root.path
        else { throw LocalFailure("Choose a local data folder.") }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        var files = [UUID: [URL]]()
        for name in names.sorted() where name.hasPrefix("gaze-map-") && name.hasSuffix(".json") {
            let url = root.appendingPathComponent(name, isDirectory: false)
            try Task.checkCancellation()
            guard let bytes = try? CameraMetadata.readFile(url),
                let header = try? JSONDecoder().decode(Header.self, from: bytes)
            else { continue }
            files[header.session, default: []].append(url)
        }
        var result = [Entry]()
        for row in rows where row.canFit(instrument: false) && row.position?.isEmpty == false {
            try Task.checkCancellation()
            guard row.id.deletingLastPathComponent().path == root.appendingPathComponent("gaze").path,
                let detail = try? SessionDetail.load(row.id), let urls = files[detail.metadata.sessionID],
                row.matchesSetup(detail.row), let light = try? light(detail),
                !detail.metadata.synthetic, detail.metadata.hostClock, detail.metadata.mode.activeFormat != nil
            else { continue }
            for file in urls {
                guard let info = try? GazeProfile.read(file, fit: detail.row), !info.instrument else { continue }
                result.append(
                    Entry(
                        fit: detail.row, saved: .init(url: file, info: info), light: light,
                        setup: try CollectionGeometry(detail).signature()))
            }
        }
        return result.sorted { $0.fit.started > $1.fit.started }
    }
}

extension GazeCatalog {
    static func candidate(_ entry: Entry) throws -> GazeCandidate {
        let current = try SessionDetail.load(entry.fit.id)
        guard current.row.matchesSetup(entry.fit), current.row.lighting == entry.fit.lighting,
            try CollectionGeometry(current).signature() == entry.setup, try light(current) == entry.light,
            let digest = entry.saved.info.fileDigest,
            try GazeProfile.read(entry.id, fit: current.row).fileDigest == digest
        else { throw LocalFailure("Calibration files changed. Refresh the profile list.") }
        _ = try LiveGazePlan(profile: entry.saved.info, metadata: current.metadata, display: current.display)
        return GazeCandidate(
            profile: entry.saved.info, light: entry.light,
            label: "\(current.row.day) · \(current.row.gazeSetup) · \(entry.saved.info.session.prefix(8))")
    }
}

extension GazeCalibration {
    func selectSetup(_ entry: GazeCatalog.Entry, from entries: [GazeCatalog.Entry]) {
        guard !busy else { return }
        reset()
        instrument = false
        fitURL = entry.fit.id
        saved = entry.saved
        adaptive =
            [entry]
            + entries.filter {
                $0.id != entry.id && $0.fit.matchesSetup(entry.fit) && $0.setup == entry.setup
            }
    }
}
