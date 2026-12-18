import Foundation

struct RecordingSetup {
    var plan: SessionPlan {
        didSet {
            if oldValue.options != plan.options { reportSeconds = nil }
        }
    }
    var cameraID: String
    var format: String
    var root: URL?
    var reportSeconds: Int?
    var suggestedSeconds: Int { reportSeconds ?? plan.suggestedSeconds }
    var customSeconds: String?
    var seconds: String {
        get { customSeconds ?? String(suggestedSeconds) }
        set { customSeconds = newValue }
    }

    var validDuration: Bool {
        guard let value = Int(seconds), (1...86400).contains(value), let scenario = plan.scenario else { return false }
        return Double(value) > scenario.minimumSeconds
    }
    var breakMinutes = 10
    var recordScreen = false
    var systemAudio = false
    var microphone = false
    var sources: [SoundSource] {
        SoundSource.allCases.filter { $0 == .system ? systemAudio : microphone }
    }
    var position = ""
    var placement: CameraPlacement?
    var guidePosition: String {
        guard let placement else { return position }
        return placement.centered ? "front" : "angled"
    }
    var collectionID: UUID?
    var lighting = ""
    var distance = ""
    var zoom = ""
    var corners = ""
    var requiredLens: String?
    var profile: URL?
    var profileDigest: String?

    @concurrent func preparePreview() async throws -> (RecordingSetup, RecordingContext) {
        let settings = try validate()
        var configuration = self
        configuration.profileDigest = settings.profile.map(LensProfile.digest)
        return (configuration, settings)
    }

    mutating func prepareRepeat(_ indices: [Int], remaining: Int? = nil) {
        plan.sourceSteps = indices
        reportSeconds = nil
        customSeconds = remaining.map { String($0) }
        recordScreen = false
        systemAudio = false
        microphone = false
        profileDigest = nil
    }

    var metadata: [String] {
        var result = [String]()
        for (option, input) in [
            ("--camera-position", position), ("--lighting", lighting), ("--distance-mm", distance),
            ("--zoom-setting", zoom),
            ("--screen-corners-mm", corners),
        ] {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result += [option, text] }
        }
        if let placement { result += ["--camera-placement", placement.argument] }
        if let collectionID { result += ["--collection-id", collectionID.uuidString] }
        if let profile { result += ["--camera-profile", profile.path] }
        if let profileDigest { result += ["--camera-profile-sha256", profileDigest] }
        return result
    }

    var cameraOptions: [String] { ["--camera", cameraID, "--format", format] }

    var bytes: Int64? {
        guard let request = try? CaptureRequest(arguments: cameraOptions), let duration = Int(seconds),
            (1...86400).contains(duration)
        else { return nil }
        let extra =
            (recordScreen ? ScreenTrack.budget(Double(duration)) : 0)
            + RecordingAudio.budget(Double(duration), count: sources.count)
        return RecordingSpace.required(size: request.mode.size, seconds: Double(duration), additionalBytes: extra)
    }

    func validate() throws -> RecordingContext {
        guard (1...60).contains(breakMinutes) else {
            throw LocalFailure("Choose a break interval from 1 to 60 minutes.")
        }
        guard let root, root.lastPathComponent == "data" else { throw LocalFailure("Choose a local data folder.") }
        guard validDuration, let scenario = plan.scenario, let duration = Int(seconds), let bytes else {
            throw LocalFailure("Allow time for all steps and breaks. Use a whole number of seconds up to 86400.")
        }
        let path = try RecordingLimits.directory(root.path)
        guard path.path == root.path,
            try RecordingLimits.directory(path.appendingPathComponent("gaze").path).path == path.path + "/gaze",
            FileManager.default.isWritableFile(atPath: path.path)
        else {
            throw LocalFailure("Choose a writable data folder without symbolic links.")
        }
        try RecordingSpace.check(path, required: bytes)
        let gaze = path.appendingPathComponent("gaze")
        try GuidedCatalog.check(gaze, day: GuidedCatalog.today, split: plan.split, seconds: Double(duration))
        var context = RecordingContext(
            selector: cameraID, configuration: "", hostClock: false, started: "",
            seconds: Double(duration), plannedTargets: scenario.steps.count)
        try context.configure(metadata)
        if let requiredLens, context.profile.map(LensProfile.digest) != requiredLens {
            throw LocalFailure(
                "Choose the same lens profile as the previous segment, or start a new collection profile.")
        }
        return context
    }

    func launch(folder: URL, day: String) -> [String] {
        ["--record", folder.path, seconds, "--session-day", day, "--scenario"] + plan.options + cameraOptions + metadata
            + (recordScreen ? ["--record-screen"] : []) + sources.map(\.flag)
    }

    static func removeEmptyAttempt(_ folder: URL) {
        // rmdir is atomic and cannot remove a recording, even if a child started to write.
        _ = rmdir(folder.path)
    }

    func prepareFolder() throws -> URL {
        _ = try validate()
        guard let root else { throw LocalFailure("Select a data folder.") }
        let folder = root.appendingPathComponent("gaze").appendingPathComponent(
            "\(GuidedCatalog.today)-\(plan.split)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}

struct PreviewCadence {
    private var stamps = [Double]()
    private(set) var drops = 0

    mutating func drop() {
        stamps.removeAll(keepingCapacity: true)
        drops += 1
    }

    mutating func observe(_ pts: Double) {
        guard pts.isFinite else { return drop() }
        if let previous = stamps.last, pts <= previous || pts - previous > 1.6 * VirtualCamera.frameDuration.seconds {
            drop()
        }
        stamps.append(pts)
        if stamps.count > 31 { stamps.removeFirst() }
    }

    var fps: Double? {
        guard let first = stamps.first, let last = stamps.last, last > first else { return nil }
        return Double(stamps.count - 1) / (last - first)
    }
    var stable: Bool { stamps.count == 31 && abs((fps ?? 0) - 30) <= 1 }
}
