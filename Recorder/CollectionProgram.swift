import Foundation

/// A position label and an optional operator-supplied spatial profile.
struct CollectionProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var lighting = "day"
    var position = "front"
    var placement: CameraPlacement?
    var distance = 600
    var camera = ""
    var split = "train"
    var seed: UInt32 = 1
    var scenarios: [RecordingScenario.Name] = [.grid, .head, .eyelids, .camera]

    var dates: [String: String]?
    var quotas: [String: CollectionQuota]?

    func quota(_ name: RecordingScenario.Name) -> CollectionQuota {
        quotas?[name.rawValue] ?? CollectionQuota()
    }

    var label: String { "\(lighting) · \(position) · \(distance) mm" }

    var valid: Bool {
        let labels = [lighting, position]
        return placement?.valid(for: position) != false
            && labels.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 128 && !$0.hasPrefix("--")
                    && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            } && distance > 0 && camera.count == 64 && camera.allSatisfy(\.isHexDigit)
            && !scenarios.isEmpty && Set(scenarios).count == scenarios.count
            && scenarios.allSatisfy { $0.splits.contains(split) && quota($0).valid }
            && Set(quotas?.keys.map { $0 } ?? []).isSubset(of: Set(scenarios.map(\.rawValue)))
    }

    static func lightingSeries(camera: String) -> [Self] {
        let values = [
            ("day", "front", 600), ("day", "front", 800), ("evening", "front", 600),
            ("lamp", "front", 600), ("left light", "left", 600), ("right light", "right", 600),
            ("diffuse", "above", 500), ("dim", "front", 700),
        ]
        return values.enumerated().map { index, item in
            Self(lighting: item.0, position: item.1, distance: item.2, camera: camera, seed: UInt32(index + 1))
        }
    }
}

/// Compare settings without keeping calibration files or image data in the library index.
struct CollectionGeometry: Encodable {
    let placement: CameraPlacement?
    let mode: CameraModeKey
    let lens: String?
    let corners: [Double]?
    let screen: String
    let dimensions: [Double]

    init(_ item: SessionDetail) {
        let display = item.display
        placement = item.metadata.placement
        mode = item.metadata.mode
        lens = item.metadata.profile.map(LensProfile.digest)
        corners = item.metadata.screenCornersMM
        screen = display.displayName
        dimensions = [
            display.widthPoints, display.heightPoints, display.topInsetPoints,
            Double(display.widthPixels), Double(display.heightPixels),
        ]
    }

    func signature() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

struct CollectionContribution: Sendable {
    let placement: CameraPlacement?
    let geometry: Data
    let format: String
    let zoom: String
    let corners: [Double]?
    let lens: String?
    let id: UUID
    let scenario: RecordingScenario.Name
    let seed: UInt32
    let rounds: Int
    let split, camera, position, lighting: String
    let distance: Double
    let accepted: Set<Int>
    let remainingSeconds: Int?
    let started: String

    init?(_ detail: SessionDetail) {
        let meta = detail.metadata
        guard let id = meta.collectionID, let position = meta.position, let lighting = meta.lighting,
            let distance = meta.distanceMM, !meta.synthetic, meta.hostClock,
            detail.issue == nil, let report = detail.report, report.usable,
            report.sessionID == meta.sessionID, report.scenario.split == detail.split
        else { return nil }
        let geometry = CollectionGeometry(detail)
        guard let signature = try? geometry.signature() else { return nil }
        self.geometry = signature
        format =
            meta.mode.configuration.split(separator: ",").first.map(String.init)?.replacingOccurrences(
                of: "active ", with: "") ?? ""
        zoom = meta.mode.zoom
        corners = meta.screenCornersMM
        lens = geometry.lens
        self.id = id
        self.position = position
        placement = meta.placement
        self.lighting = lighting
        self.distance = distance
        camera = meta.mode.cameraKey
        split = detail.split
        seed = report.scenario.seed
        rounds = report.scenario.rounds
        scenario = report.scenario.name
        remainingSeconds = report.remainingSeconds
        started = report.started
        accepted = Set(report.visits.compactMap { $0.outcome.accepted ? $0.sourceIndex : nil })
    }

    func matches(_ profile: CollectionProfile, name: RecordingScenario.Name) -> Bool {
        id == profile.id && name == scenario && rounds == profile.quota(name).visits && seed == profile.seed
            && split == profile.split
            && camera == profile.camera && position == profile.position && lighting == profile.lighting
            && placement == profile.placement && distance == Double(profile.distance)
    }
}

struct CollectionTask: Identifiable {
    let profile: CollectionProfile
    let name: RecordingScenario.Name
    let steps: [ScenarioStep]
    let remaining: [Int]
    private let acceptedDates: [Int: Set<String>]
    var available: [Int] { available(on: GuidedCatalog.today) }

    func available(on day: String) -> [Int] {
        let quota = profile.quota(name)
        if quota.days == 1 { return remaining }
        let progress = quota.progress(steps, dates: acceptedDates, today: day)
        return remaining.filter { progress.available.contains($0) }
    }
    let prior: CollectionContribution?
    var remainingSeconds: Int? { prior?.remainingSeconds }
    let setupCount: Int

    var id: String { profile.id.uuidString + name.rawValue }
    var day: String? { profile.dates?[name.rawValue] }
    var completed: Int { steps.count - remaining.count }

    init(profile: CollectionProfile, name: RecordingScenario.Name, contributions: [CollectionContribution]) throws {
        self.profile = profile
        self.name = name
        let quota = profile.quota(name)
        let plan = try RecordingScenario.make(
            name: name, seed: profile.seed, split: profile.split, rounds: quota.visits)
        steps = plan.steps
        let matches = contributions.filter { $0.matches(profile, name: name) }
        let groups = Dictionary(grouping: matches, by: \.geometry)
        setupCount = groups.count
        let today = GuidedCatalog.today
        var progress = quota.progress(steps, dates: [:], today: today)
        var best: CollectionContribution?
        var bestDates = [Int: Set<String>]()
        for group in groups.values {
            var dates = [Int: Set<String>]()
            for item in group {
                for index in item.accepted { dates[index, default: []].insert(String(item.started.prefix(10))) }
            }
            let candidate = quota.progress(steps, dates: dates, today: today)
            guard let latest = group.max(by: { $0.started < $1.started }) else { continue }
            if (candidate.done.count, latest.started) > (progress.done.count, best?.started ?? "") {
                progress = candidate
                best = latest
                bestDates = dates
            }
        }
        prior = best
        remaining = plan.steps.indices.filter { !progress.done.contains($0) }
        acceptedDates = bestDates
    }

    func counts(pose: String) -> (done: Int, total: Int)? {
        let indices = steps.indices.filter { pose.isEmpty || steps[$0].pose.rawValue == pose }
        guard !indices.isEmpty else { return nil }
        let missing = Set(remaining)
        return (indices.count(where: { !missing.contains($0) }), indices.count)
    }

    var poses: [String] {
        let missing = Set(remaining)
        return Dictionary(grouping: steps.indices) { steps[$0].pose.rawValue }.sorted { $0.key < $1.key }.map {
            "\($0.key) \($0.value.count(where: { !missing.contains($0) }))/\($0.value.count)"
        }
    }
}

struct CollectionProgram: Codable, Equatable {
    var profiles = [CollectionProfile]()
    var breakMinutes = 10
    var version = 1

    func tasks(_ rows: [LibrarySession]) throws -> [CollectionTask] {
        try validate()
        let results = rows.compactMap { $0.status == .invalid ? nil : $0.contribution }
        return try profiles.flatMap { profile in
            try profile.scenarios.map { try CollectionTask(profile: profile, name: $0, contributions: results) }
        }
    }

    static func next(in tasks: [CollectionTask], split: String?, today: String = GuidedCatalog.today) -> CollectionTask?
    {
        let reserved = split ?? tasks.first { $0.day == today && !$0.remaining.isEmpty }?.profile.split
        return tasks.filter {
            !$0.available(on: today).isEmpty && ($0.day ?? today) <= today
                && (reserved == nil || reserved == $0.profile.split)
        }.min { ($0.day ?? "~") < ($1.day ?? "~") }
    }

    mutating func schedule(_ items: [CollectionTask], on day: String?, today: String, split: String?) throws {
        if let day {
            guard day >= today else { throw RecorderError.file("Choose today or a later date.") }
            if day == today, let split, items.contains(where: { $0.profile.split != split }) {
                throw RecorderError.file("Today already has \(split) recordings. Choose another day.")
            }
        }
        var updated = self
        for item in items {
            guard !item.remaining.isEmpty, let index = profiles.firstIndex(of: item.profile) else {
                throw RecorderError.file("The task changed. Select an unfinished task again.")
            }
            var dates = updated.profiles[index].dates ?? [:]
            dates[item.name.rawValue] = day
            updated.profiles[index].dates = dates.isEmpty ? nil : dates
        }
        try updated.validate()
        self = updated
    }

    private func checkDates() throws {
        var splits = [String: String]()
        let format = Date.ISO8601FormatStyle().year().month().day()
        for profile in profiles {
            for (key, day) in profile.dates ?? [:] {
                guard profile.scenarios.contains(where: { $0.rawValue == key }),
                    day.count == 10, let date = try? format.parse(day), date.formatted(format) == day
                else { throw RecorderError.file("Invalid scenario or date in the recording plan.") }
                if let other = splits[day], other != profile.split {
                    throw RecorderError.file(
                        "\(day) is reserved for \(other). Choose a different day for \(profile.split).")
                }
                splits[day] = profile.split
            }
        }
    }

    private func validate() throws {
        try checkDates()
        guard version == 1, (1...60).contains(breakMinutes), profiles.count <= 100,
            Set(profiles.map(\.id)).count == profiles.count, profiles.allSatisfy(\.valid)
        else { throw RecorderError.file("Check the collection profiles, scenarios and break interval.") }
    }

    private static func file(_ root: URL) throws -> URL {
        guard root.lastPathComponent == "data", try RecordingLimits.directory(root.path).path == root.path else {
            throw RecorderError.file("Choose a local data folder without links.")
        }
        return root.appendingPathComponent("collection.json")
    }

    static func load(_ root: URL) throws -> Self {
        let url = try file(root)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let result = try JSONDecoder().decode(Self.self, from: CameraMetadata.readFile(url))
        try result.validate()
        return result
    }

    func save(_ root: URL, replacing previous: Self) throws {
        try validate()
        guard try Self.load(root) == previous else {
            throw RecorderError.file("The program changed. Reload the folder before editing.")
        }
        let file = try Self.file(root)
        let data = try JSONEncoder().encode(self)
        guard data.count <= 65536 else { throw RecorderError.file("The collection is too large.") }
        try publishRecordingFile(data, at: file, replacing: true)
    }
}
