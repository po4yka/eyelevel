import Foundation
import Testing

struct RecordingAuditTests {
    private let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)

    @Test func dayBoundary() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try Date("2026-03-08T23:59:30-04:00", strategy: .iso8601)
        try GuidedCatalog.checkDay("2026-03-08", seconds: 29, now: start, zone: zone)
        #expect(throws: RecorderError.self) {
            try GuidedCatalog.checkDay("2026-03-08", seconds: 30, now: start, zone: zone)
        }
        #expect(throws: RecorderError.self) {
            try GuidedCatalog.checkDay("2026-03-09", seconds: 1, now: start, zone: zone)
        }
    }

    @Test(arguments: ["--capture-day", "--session-day"])
    func launchDate(_ flag: String) throws {
        let limits = try #require(RecordingLimits(seconds: "86400", targets: "1"))
        #expect(throws: RecorderError.self) { try limits.checkDay(arguments: [flag]) }
        #expect(throws: RecorderError.self) { try limits.checkDay(arguments: [flag, "2000-01-01"]) }
    }

    @Test func catalogScopeAndFirstLaunch() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let data = base.appendingPathComponent("data")
        let gaze = data.appendingPathComponent("gaze")
        let other = data.appendingPathComponent("recordings")
        let day = GuidedCatalog.today
        try GuidedCatalog.check(gaze, day: day, split: "train")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try GuidedCatalog.check(gaze, day: day, split: "train")
        let url = other.appendingPathComponent("catalog.json")
        try publishRecordingFile(Data("[{\"day\":\"\(day)\",\"split\":\"train\"}]".utf8), at: url)
        try GuidedCatalog.check(gaze, day: day, split: "train")
        #expect(throws: RecorderError.self) { try GuidedCatalog.check(gaze, day: day, split: "test") }
        try publishRecordingFile(Data("broken".utf8), at: url, replacing: true)
        #expect(throws: RecorderError.self) { try GuidedCatalog.check(gaze, day: day, split: "train") }
    }

    @Test func privatePublicationAndEmptyFolder() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let manager = FileManager.default
        let attempt = base.appendingPathComponent("attempt")
        try manager.createDirectory(at: attempt, withIntermediateDirectories: true)
        RecordingSetup.removeEmptyAttempt(attempt)
        #expect(!manager.fileExists(atPath: attempt.path))
        try manager.createDirectory(at: attempt, withIntermediateDirectories: false)
        let file = attempt.appendingPathComponent("report.json")
        try publishRecordingFile(Data([1]), at: file)
        #expect(throws: (any Error).self) { try publishRecordingFile(Data([2]), at: file) }
        RecordingSetup.removeEmptyAttempt(attempt)
        #expect(try Data(contentsOf: file) == Data([1]))
        try publishRecordingFile(Data([3]), at: file, replacing: true)
        #expect(try Data(contentsOf: file) == Data([3]))
        let attrs = try manager.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        #expect(try manager.contentsOfDirectory(atPath: attempt.path) == ["report.json"])
    }

    @Test func wizardLifetime() throws {
        for split in ["train", "test"] {
            let process = Process()
            _ = try QualityChannel.attach(to: process, split: split, budget: 60)
            #expect(process.environment?[RecordingParent.key] == String(getpid()))
        }
        #expect(!RecordingParent.exited(owner: nil, parent: 1))
        #expect(!RecordingParent.exited(owner: 23, parent: 23))
        #expect(RecordingParent.exited(owner: 23, parent: 1))
    }

    @Test func starterUsesCoverageGoals() throws {
        let profiles = try CollectionQuota.starter(camera: CameraModeKey.key("test"))
        #expect(profiles.map(\.split) == ["train", "validation", "evaluator", "test"])
        let tasks = try CollectionProgram(profiles: profiles).tasks([])
        let totalSteps = tasks.map { $0.steps.count }.reduce(0, +)
        #expect(totalSteps == 420)
        #expect(tasks.contains { $0.name == .occlusions && $0.profile.split == "train" })
        let camera = try #require(tasks.first { $0.name == .camera })
        #expect(camera.recordingPlan.rounds == 10)
        #expect(camera.steps.reduce(0) { $0 + $1.seconds } == 1800)
        #expect(camera.available.count == 9 * 12)
        let fine = try #require(tasks.first { $0.name == .fine })
        #expect(fine.recordingPlan.sourceSteps == Array(0..<18))
        #expect(fine.recordingPlan.scenario?.steps.count == 18)
        let quota = fine.profile.quota(.fine)
        let dates = Dictionary(uniqueKeysWithValues: fine.steps.indices.map { ($0, Set(["day1"])) })
        let same = quota.progress(fine.steps, dates: dates, today: "day1")
        #expect(same.done.count == 18 && same.available.isEmpty)
        let later = quota.progress(fine.steps, dates: dates, today: "day2")
        #expect(later.available == Set(18..<36))
        var repeated = dates
        for i in later.available { repeated[i] = ["day2"] }
        let done = quota.progress(fine.steps, dates: repeated, today: "day2")
        #expect(done.done.count == 36 && done.available.isEmpty)
    }

    @Test func validateCatalogAssignments() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("catalog.json")
        let valid = #"[{"day":"2028-02-29","split":"auxiliary_only"}]"#
        try publishRecordingFile(Data((String(repeating: " ", count: 65536) + valid).utf8), at: file)
        #expect(try GuidedCatalog.assignments(base) == ["2028-02-29": "auxiliary_only"])
        for row in [
            #"{"day":"2027-02-29","split":"train"}"#, #"{"day":"20280229","split":"test"}"#,
            #"{"day":"2028-02-29","split":"other"}"#,
            #"{"day":"2028-02-29","split":"train"},{"day":"2028-02-29","split":"test"}"#,
        ] {
            try publishRecordingFile(Data("[\(row)]".utf8), at: file, replacing: true)
            #expect(throws: RecorderError.self) { try GuidedCatalog.assignments(base) }
        }
    }

    @Test @MainActor func plannerUsesAllCatalogs() async throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let data = base.appendingPathComponent("data")
        let other = data.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let url = other.appendingPathComponent("catalog.json")
        let day = GuidedCatalog.today
        try publishRecordingFile(Data("[{\"day\":\"\(day)\",\"split\":\"test\"}]".utf8), at: url)
        var program = try CollectionProgram(profiles: CollectionQuota.starter(camera: CameraModeKey.key("test")))
        try program.save(data, replacing: .init())
        let library = SessionLibrary(preferences: preferences)
        await library.refresh(data).value
        #expect(library.rows.isEmpty && library.todaySplit == "test")
        #expect(library.nextTask?.profile.split == "test")
        let training = try #require(library.tasks.first { $0.profile.split == "train" })
        #expect(throws: RecorderError.self) {
            try program.schedule([training], on: day, today: day, split: library.todaySplit)
        }
        try publishRecordingFile(Data("broken".utf8), at: url, replacing: true)
        await library.refresh(data).value
        #expect(library.programError != nil && library.nextTask == nil)
        library.close()
        #expect(library.todaySplit == nil)
    }
}
