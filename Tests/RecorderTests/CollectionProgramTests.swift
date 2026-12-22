import AppKit
import CoreMedia
import Foundation
import SwiftUI
import Testing

struct CollectionProgramTests {
    private let selector = "program camera"

    private func localRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func persistAndValidateProgram() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var program = try CollectionProgram(profiles: CollectionQuota.starter(camera: CameraModeKey.key(selector)))
        try program.save(root, replacing: .init())
        let loaded = try CollectionProgram.load(root)
        #expect(loaded == program)
        let tasks = try loaded.tasks([])
        let lights = CollectionProfile.lightingSeries(camera: CameraModeKey.key(selector))
        #expect(try CollectionProgram(profiles: lights).tasks([]).count == 32)
        #expect(tasks.count == 12 && tasks.allSatisfy { $0.completed == 0 })
        #expect(tasks[1].poses.count == 5 && tasks[1].remaining.count == 45)
        #expect(throws: RecorderError.self) { try program.save(root, replacing: .init()) }
        program.profiles[0].split = "test"
        #expect(throws: RecorderError.self) { try program.save(root, replacing: loaded) }
        #expect(try CollectionProgram.load(root) == loaded)
        let path = root.appendingPathComponent("collection.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: root)
        #expect(throws: (any Error).self) { try CollectionProgram.load(root) }
    }

    @Test @MainActor func resumeAfterRestart() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot, .head])
        try CollectionProgram(profiles: [profile]).save(root, replacing: .init())
        try segment(root, profile: profile, index: 0)
        try segment(root, profile: profile, index: 2)
        let saved = try CollectionProgram.load(root)
        let rows = try LibrarySession.scan(root)
        #expect(rows.count == 2)
        let tasks = try saved.tasks(rows + rows)
        #expect(tasks[0].remaining == [1, 3, 4, 5, 6, 7, 8])
        #expect(tasks[1].completed == 0)
        let dashboard = DashboardData(rows: rows, tasks: tasks)
        #expect(dashboard.measured == 2 && dashboard.seconds == 1)
        #expect(dashboard.completed == 0 && dashboard.remaining == 2)
        #expect(tasks[0].estimatedSeconds == 45)
        #expect(tasks[0].recordingPlan.sourceSteps == tasks[0].remaining)
        let wizard = RecordingWizard()
        wizard.prepareCollection(tasks[0], root: root, cameraID: "", minutes: 5)
        #expect(!wizard.hasDraft)
        wizard.setup.prepareRepeat(tasks[0].remaining, remaining: tasks[0].remainingSeconds)
        #expect(wizard.setup.seconds == "45" && wizard.setup.sources.isEmpty && !wizard.setup.recordScreen)
        var scheduled = saved
        try scheduled.schedule(tasks, on: GuidedCatalog.today, today: GuidedCatalog.today, split: "train")
        try scheduled.save(root, replacing: saved)
        let restored = try CollectionProgram.load(root).tasks(rows)
        #expect(restored[0].remaining == tasks[0].remaining && restored[0].day == GuidedCatalog.today)
        var rejected = rows
        rejected[0].status = .invalid
        #expect(try saved.tasks(rejected)[0].completed == 1)
        var changed = saved
        changed.profiles[0].position = "above"
        #expect(try changed.tasks(rows)[0].completed == 0)
        changed.profiles[0] = profile
        changed.profiles[0].lighting = "lamp"
        #expect(try changed.tasks(rows)[0].completed == 0)
    }

    @Test func completedDashboardTask() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot])
        for index in 0..<9 { try segment(root, profile: profile, index: index) }
        let rows = try LibrarySession.scan(root)
        let tasks = try CollectionProgram(profiles: [profile]).tasks(rows)
        let dashboard = DashboardData(rows: rows, tasks: tasks)
        #expect(dashboard.completed == 1 && dashboard.remaining == 0 && dashboard.percent == 100)
        #expect(dashboard.fraction == 1 && dashboard.hdBytes == 0 && dashboard.fullHDBytes == 0)
        #expect(CollectionProgram.next(in: tasks, split: "train") == nil)
        var program = CollectionProgram(profiles: [profile])
        #expect(throws: RecorderError.self) {
            try program.schedule(tasks, on: GuidedCatalog.today, today: GuidedCatalog.today, split: nil)
        }
    }

    @Test func missingFaceDoesNotChangeCoverage() async throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot])
        try segment(root, profile: profile, index: 2)
        let row = try #require(try LibrarySession.scan(root).first)
        let detail = try SessionDetail.load(row.id)
        let report = try #require(detail.report)
        let samples = try await ConditionSample.inspect(report, stream: detail.stream)
        #expect(samples.count == 1 && samples.first?.id == 2)
        #expect(samples.first?.lighting?.values[.scene] != nil)
        #expect(samples.first?.lighting?.values[.face] == nil)
        #expect(samples.first?.head == nil && samples.first?.issue != nil)
        let folder = detail.stream.deletingLastPathComponent().deletingLastPathComponent()
        let usable: Bool = try await withCheckedThrowingContinuation { completion in
            DispatchQueue.main.async {
                ChatCapture(folder: folder).finish(plan: report.scenario, key: report.cameraKey) {
                    completion.resume(with: $0)
                }
            }
        }
        #expect(usable)
        let summary = try JSONDecoder().decode(
            ChatCapture.Summary.self, from: Data(contentsOf: folder.appendingPathComponent("chat-result.json")))
        #expect(summary.conditions?.sampledSteps == 1 && summary.conditions?.advice["Expected one face."] == 1)
        #expect(summary.missing.isEmpty && summary.recommendation == "accept")
        let program = CollectionProgram(profiles: [profile])
        #expect(try program.tasks(LibrarySession.scan(root))[0].completed == 1)
    }

    @Test func separateSetupsAndRespectSplit() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot, .head])
        try segment(root, profile: profile, index: 0)
        try segment(root, profile: profile, index: 3, mode: "other format")
        let tasks = try CollectionProgram(profiles: [profile]).tasks(LibrarySession.scan(root))
        #expect(tasks[0].setupCount == 2 && tasks[0].completed == 1)
        #expect(tasks[0].counts(pose: "level")?.done == 1)
        #expect(tasks[0].counts(pose: "left") == nil)
        #expect(tasks[1].counts(pose: "left")?.total == 9)
        #expect(CollectionProgram.next(in: tasks, split: "validation") == nil)
        #expect(CollectionProgram.next(in: tasks, split: "train")?.id == tasks[0].id)
    }

    @Test func placementRoundTrip() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot])
        let left = try #require(CameraPlacement.Preset.left.placement(at: 600))
        profile.placement = left
        let program = CollectionProgram(profiles: [profile])
        try program.save(root, replacing: .init())
        try segment(root, profile: profile, index: 0)
        profile.placement = CameraPlacement.Preset.right.placement(at: 600)
        try segment(root, profile: profile, index: 1)
        let rows = try LibrarySession.scan(root)
        let tasks = try CollectionProgram.load(root).tasks(rows)
        #expect(tasks[0].completed == 1 && !tasks[0].remaining.contains(0))
        #expect(tasks[0].remaining.contains(1))
        #expect(try CollectionProgram(profiles: [profile]).tasks(rows)[0].remaining.contains(0))
        profile.placement = nil
        #expect(try CollectionProgram(profiles: [profile]).tasks(rows)[0].completed == 0)
    }

    private func selection(_ root: URL, profile: CollectionProfile, index: Int) throws -> RecordingSetup {
        let name = try #require(profile.scenarios.first)
        let selection = SessionPlan(
            name: name, split: profile.split, seed: profile.seed, rounds: profile.quota(name).visits,
            sourceSteps: [index])
        var setup = RecordingSetup(
            plan: selection, cameraID: selector,
            format: "1280x720:1", root: root, customSeconds: "60")
        setup.lighting = profile.lighting
        setup.position = profile.position
        setup.placement = profile.placement
        setup.distance = String(profile.distance)
        setup.collectionID = profile.id
        return setup
    }

    private func segment(
        _ root: URL, profile: CollectionProfile, index: Int, mode: String = "hd", remaining: Int = 45,
        activeFormat: ActiveCameraFormat? = nil
    ) throws {
        let setup = try selection(root, profile: profile, index: index)
        let folder = try setup.prepareFolder()
        let plan = try #require(setup.plan.scenario)
        let session = folder.appendingPathComponent("time")
        let stream = session.appendingPathComponent("camera")
        let writer = try FrameStreamWriter(directory: stream)
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 12)
        for tick in 30...45 {
            try writer.append(
                buffer, time: CMTime(value: Int64(tick), timescale: 30),
                hostSeconds: Double(tick) / 30, effects: [:])
        }
        let header = TargetSession(
            sessionID: writer.sessionID, scenario: plan, displayName: "Test", widthPoints: 100,
            heightPoints: 100, topInsetPoints: 0, widthPixels: 200, heightPixels: 200, widthMillimeters: 100,
            heightMillimeters: 100, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let log = try TargetLog(directory: session, session: header)
        let target = plan.steps[0].target
        try log.append(TargetEvent(kind: .shown, hostSeconds: 1, target: target).testPresentation())
        try log.append(
            TargetEvent(kind: .answered, hostSeconds: 1.45, target: target, answer: target.orientation)
                .testPresentation())
        var context = RecordingContext(
            selector: selector, configuration: mode, hostClock: true,
            started: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current)), seconds: 60, plannedTargets: 1)
        try context.configure(setup.launch(folder: folder, day: GuidedCatalog.today))
        context.activeFormat = activeFormat
        context.remainingSeconds = remaining
        try writer.close(targetsSHA256: log.close(), context: context)
        let report = try RecordingReport.verify(stream, plan: plan, folder: folder)
        try GuidedCatalog.finish(report, stream: stream, scenario: plan, day: GuidedCatalog.today)
    }

    @Test @MainActor func clockAndRest() {
        let window = RecordingWindow(start: 20, seconds: 90)
        #expect(window.pause(at: 35.2) == 74)
        #expect(!window.contains(35.2) && !window.contains(90))
        window.stop(at: 108)
        #expect(window.deadline == 35.2)
        let wizard = RecordingWizard()
        wizard.noteCapture(seconds: 47, minutes: 1, budget: 60, now: 100)
        #expect(wizard.restBudget(minutes: 1, now: 110) == 13)
        wizard.noteCapture(seconds: 13, minutes: 1, budget: 13, now: 123)
        #expect(wizard.restBudget(minutes: 1, now: 180) == 0)
        #expect(wizard.restBudget(minutes: 1, now: 183) == 60)
    }

    @Test func waitForFrameBeforePause() {
        let window = RecordingWindow(start: 10, seconds: 30)
        #expect(window.pauseAction(request: 12, now: 12.01, lastFrame: nil, onset: nil) == .wait)
        #expect(window.pauseAction(request: 12, now: 12.01, lastFrame: 11.99, onset: 12) == .wait)
        #expect(window.pauseAction(request: 12, now: 12.05, lastFrame: 12, onset: 12) == .close)
        #expect(window.pauseAction(request: 12, now: 13.1, lastFrame: 11.99, onset: 12) == .fail)
    }

    @Test func restSuggestionUsesAnswersOnly() {
        let outcomes: [RecordingReport.Outcome] = [.correct, .wrong, .timeout, .correct, .wrong, .missing, .completed]
        let visits = outcomes.enumerated().map { index, value in
            RecordingReport.Visit(sourceIndex: index, outcome: value, correctAnswer: value == .correct)
        }
        #expect(RecordingReport.restSuggested(visits))
        #expect(!RecordingReport.restSuggested(Array(visits.dropFirst())))
        #expect(!RecordingReport.restSuggested(visits + Array(repeating: visits[0], count: 5)))
    }

    @Test func headAxesAndMissingReadings() throws {
        let level = try #require(HeadReading(yaw: 22, pitch: 10, roll: 3))
        let turn = try #require(HeadReading(yaw: 40, pitch: 10, roll: 4))
        let tilt = try #require(HeadReading(yaw: 20, pitch: -6, roll: 4))
        #expect(level.advice(for: .level, relativeTo: level) == nil)
        #expect(turn.advice(for: .left, relativeTo: level) == nil)
        #expect(turn.advice(for: .down, relativeTo: level) != nil)
        #expect(tilt.advice(for: .down, relativeTo: level) == nil)
        #expect(HeadReading(yaw: .nan, pitch: 10, roll: 0) == nil)
    }
}

extension CollectionProgramTests {
    @Test func calendarAndQueue() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.grid, .pilot, .head])
        var program = CollectionProgram(profiles: [profile])
        let today = "2028-02-29"
        let tasks = try program.tasks([])
        try program.schedule([tasks[2]], on: today, today: today, split: nil)
        try program.save(root, replacing: .init())
        let saved = try CollectionProgram.load(root)
        let queue = try saved.tasks([])
        #expect(queue.map(\.day) == [nil, nil, today])
        #expect(CollectionProgram.next(in: queue, split: nil, today: today)?.id == tasks[2].id)
        #expect(CollectionProgram.next(in: queue, split: nil, today: "2028-03-01")?.id == tasks[2].id)
        try program.schedule(queue, on: "2028-03-01", today: today, split: nil)
        let later = try program.tasks([])
        #expect(CollectionProgram.next(in: later, split: nil, today: today) == nil)
        #expect(CollectionProgram.next(in: later, split: nil, today: "2028-03-01")?.id == tasks[0].id)
        try program.schedule(later, on: nil, today: today, split: nil)
        #expect(program.profiles == [profile])
    }

    @Test func rejectCalendarConflictsAtomically() throws {
        let camera = CameraModeKey.key(selector)
        let train = CollectionProfile(camera: camera, scenarios: [.pilot])
        let test = CollectionProfile(camera: camera, split: "test", scenarios: [.grid])
        let today = "2027-02-28"
        var program = CollectionProgram(profiles: [train, test])
        let tasks = try program.tasks([])
        for day in ["2027-02-29", "2027-03-1", "2027-02-27", "invalid"] {
            #expect(throws: RecorderError.self) {
                try program.schedule([tasks[0]], on: day, today: today, split: nil)
            }
        }
        #expect(throws: RecorderError.self) {
            try program.schedule([tasks[1]], on: today, today: today, split: "train")
        }
        try program.schedule([tasks[1]], on: today, today: today, split: nil)
        let before = program
        #expect(throws: RecorderError.self) {
            try program.schedule([tasks[0]], on: today, today: today, split: nil)
        }
        #expect(program == before)
        let queue = try program.tasks([])
        #expect(CollectionProgram.next(in: queue, split: "train", today: today)?.profile.id == train.id)
        #expect(CollectionProgram.next(in: queue, split: nil, today: today)?.profile.id == test.id)
        program.profiles[1].dates = ["pilot": today]
        #expect(throws: RecorderError.self) { try program.tasks([]) }
    }
}

extension CollectionProgramTests {
    @Test @MainActor func resumeMultiDaySelection() throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let profile = CollectionProfile(
            camera: CameraModeKey.key(selector), split: "evaluator", seed: 27, scenarios: [.fine],
            quotas: ["fine": CollectionQuota(visits: 2, days: 2)])
        let program = CollectionProgram(profiles: [profile])
        try program.save(root, replacing: .init())
        try segment(root, profile: profile, index: 0, remaining: 1)
        let rows = try LibrarySession.scan(root)
        let tasks = try CollectionProgram.load(root).tasks(rows + rows)
        let item = try #require(tasks.first)
        #expect(item.completed == 1 && item.remaining.count == 35)
        #expect(item.available == Array(1..<18))
        let later = item.available(on: "9999-12-31")
        #expect(later.count == 18 && later.starts(with: item.available))
        let repeatIndex = try #require(later.last)
        #expect(item.steps[repeatIndex].target.x == item.steps[0].target.x)
        #expect(item.steps[repeatIndex].target.y == item.steps[0].target.y)
        let wizard = RecordingWizard()
        wizard.prepareCollection(item, root: root, cameraID: selector, minutes: 10)
        #expect(wizard.hasDraft && wizard.setup.validDuration && wizard.setup.customSeconds == nil)
        #expect(wizard.setup.plan.sourceSteps == item.available)
        #expect(wizard.setup.plan.seed == 27 && wizard.setup.plan.rounds == 2)
        #expect(wizard.setup.collectionID == profile.id)
        #expect(item.estimatedSeconds(on: GuidedCatalog.today) == wizard.setup.suggestedSeconds)
        #expect(item.estimatedSeconds > wizard.setup.suggestedSeconds)
    }
}

extension CollectionProgramTests {
    @MainActor @Test func adaptiveCatalog() async throws {
        let root = try localRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var profile = CollectionProfile(camera: CameraModeKey.key(selector), scenarios: [.pilot])
        let format = ActiveCameraFormat(
            index: 1, subtype: VirtualCamera.pixelFormat, minimumSeconds: 1 / 30,
            maximumSeconds: 1 / 30, backend: "AVFoundation")
        for index in 0...2 {
            profile.lighting = "lamp-\(index)"
            profile.placement = (index == 2 ? CameraPlacement.Preset.left : .right).placement(at: 600)
            try segment(root, profile: profile, index: index, activeFormat: format)
        }
        let rows = try LibrarySession.scan(root)
        #expect(rows.count == 3)
        for row in rows { try storeMap(root, row: row) }
        let entries = try await GazeCatalog.scan(root: root, rows: rows)
        #expect(entries.count == 3)
        let draft = try selection(root, profile: profile, index: 2)
        #expect(entries.filter { $0.fit.matchesDraft(draft) }.count == 1)
        let anchor = try #require(entries.first { $0.fit.lighting == "lamp-0" })
        let model = GazeCalibration()
        model.selectSetup(anchor, from: entries)
        #expect(model.adaptive.count == 2 && model.fitURL == anchor.fit.id)
        #expect(try GazeCatalog.candidate(anchor).profile.camera == profile.camera)
        try renderProfiles(model.adaptive)
        try Data("{}".utf8).write(to: anchor.id)
        #expect(throws: (any Error).self) { try GazeCatalog.candidate(anchor) }
        model.synchronize(rows.filter { $0.lighting != "lamp-1" })
        #expect(model.adaptive.isEmpty && model.saved == nil)
    }

    @MainActor private func renderProfiles(_ entries: [GazeCatalog.Entry]) throws {
        let content = GazeSetupSummary(entries: entries).padding().frame(width: 340)
            .background(Color(nsColor: .windowBackgroundColor))
        let image = try #require(ImageRenderer(content: content).cgImage)
        #expect(image.width == 340 && image.height > 80)
    }

    private func storeMap(_ root: URL, row: LibrarySession) throws {
        let detail = try SessionDetail.load(row.id)
        let report = try #require(detail.report)
        let image = try LightingTests().image(0.48)
        let sample = try #require(LightingSample(image, face: CGRect(x: 24, y: 16, width: 80, height: 40)))
        var data = LightingReport()
        data.add(sample, stream: report.stream)
        #expect(GazeLight(data) == nil)
        for _ in 1..<5 { data.add(sample, stream: report.stream) }
        try data.save(for: report, in: row.id)
        let eye = #"{"frames":6,"fixations":3,"positions":3,"matrix":[[1,0],[0,1],[0,0]]}"#
        let json = """
            {"version":1,"session":"\(report.sessionID)","day":"\(row.day)","camera":"\(row.camera)",
            "settle":0.3,"timing_margin_ms":10,"instrument":false,"right":\(eye),"left":\(eye),
            "coverage":{"frames":8,"eligible":4,"positions":4}}
            """
        try Data(json.utf8).write(to: root.appendingPathComponent("gaze-map-\(report.sessionID).json"))
    }

}
