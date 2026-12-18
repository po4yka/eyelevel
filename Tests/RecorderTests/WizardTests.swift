import CoreImage
import CoreMedia
import Foundation
import Testing

@Suite("Recording wizard without camera access")
struct WizardTests {
    @Test func newestFrameAndCadence() throws {
        let samples = PreviewSamples()
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 1)
        for i in 0...30 {
            samples.receive(
                try LocalBuffers.sample(
                    buffer, at: CMTime(value: Int64(i), timescale: 30),
                    duration: VirtualCamera.frameDuration))
        }
        let current = try #require(samples.take())
        #expect(samples.take() == nil)
        #expect(current.cadence.stable)
        #expect(current.cadence.fps == 30)
        let image = try CameraPreview.render(current.buffer, size: .hd, context: CIContext())
        #expect(image.width == 1280)
        #expect(throws: LocalFailure.self) {
            try CameraPreview.render(current.buffer, size: .fullHD, context: CIContext())
        }
        var cadence = current.cadence
        cadence.observe(2)
        #expect(!cadence.stable)
        #expect(cadence.drops == 1)
        cadence.observe(.nan)
        #expect(cadence.fps == nil)
    }

    @Test func diagnostics() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 360, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        var cadence = PreviewCadence()
        for i in 0...30 { cadence.observe(Double(i) / 30) }
        func frame(_ faces: Int, center: Bool = false) throws -> PreviewFrame {
            PreviewFrame(
                image: try #require(context.makeImage()), faces: faces, cadence: cadence,
                effects: ["centerStage": center], time: 1)
        }
        var analysis = PreviewAnalysis()
        let eyes = [100, 260].map { x in
            [CGPoint(x: x - 32, y: 80), CGPoint(x: x, y: 70), CGPoint(x: x + 32, y: 80), CGPoint(x: x, y: 90)]
        }
        #expect(try frame(0).blocker?.contains("dark") == true)
        #expect(try frame(2).blocker != nil)
        #expect(try frame(1, center: true).blocker?.contains("Center Stage") == true)
        #expect(try analysis.analyze(frame(1), contours: eyes).blocker != nil)
        for x in 0..<360 {
            context.setFillColor(gray: x % 8 < 4 ? 0.3 : 0.7, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 160))
        }
        let clear = try analysis.analyze(frame(1), contours: eyes)
        #expect(clear.blocker == nil)
        #expect(clear.needsReview)
        #expect(clear.canStart(at: 1.2))
        #expect(!clear.canStart(at: 2))
        #expect(!clear.canStart(at: 0))
        #expect(clear.left?.width == 64)
        #expect(clear.right?.crop.width == 96)
        #expect(try analysis.analyze(frame(1), contours: []).blocker != nil)
    }

    private func checkAudio(_ initial: RecordingSetup, folder: URL, day: String) throws {
        var setup = initial
        let baseline = try #require(setup.bytes)
        func selected() -> [SoundSource] {
            SoundSource.selected(setup.launch(folder: folder, day: day))
        }
        #expect(selected().isEmpty)
        setup.microphone = true
        #expect(selected() == [.microphone])
        setup.systemAudio = true
        #expect(setup.bytes == baseline + RecordingAudio.budget(10, count: 2))
        #expect(selected() == [.system, .microphone])
        setup.microphone = false
        #expect(selected() == [.system])
    }

    @Test func sessionHandoff() throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var setup = RecordingSetup(
            plan: SessionPlan(name: .pilot), cameraID: "one camera", format: "1280x720:3",
            root: root, customSeconds: "10", lighting: "desk lamp", distance: "620")
        let folder = try setup.prepareFolder()
        let day = GuidedCatalog.today
        let arguments = setup.launch(folder: folder, day: day)
        #expect(!arguments.contains("--record-screen"))
        let baseline = try #require(setup.bytes)
        try checkAudio(setup, folder: folder, day: day)
        setup.recordScreen = true
        #expect(setup.bytes == baseline + ScreenTrack.budget(10))
        #expect(setup.launch(folder: folder, day: day).last == "--record-screen")
        let camera = try CaptureRequest(arguments: arguments)
        #expect(camera.cameraID == "one camera")
        #expect(camera.mode.index == 3)
        let plan = try #require(try RecordingScenario.parse(arguments))
        #expect(plan == setup.plan.scenario)
        let context = try setup.validate()
        #expect(context.distanceMM == 620)
        #expect(context.lighting == "desk lamp")
        try verifyCatalog(folder: folder, plan: plan, day: day)
        try GuidedCatalog.check(root, day: day, split: "train")
        #expect(throws: RecorderError.self) { try GuidedCatalog.check(root, day: day, split: "test") }
        setup.distance = "nan"
        #expect(throws: RecorderError.self) { try setup.validate() }
        setup.distance = ""
        setup.seconds = "1"
        #expect(throws: LocalFailure.self) { try setup.validate() }
        setup.seconds = "30"
        setup.lighting = "--check"
        #expect(throws: RecorderError.self) { try setup.validate() }
    }

    private func verifyCatalog(folder: URL, plan: RecordingScenario, day: String) throws {
        let session = folder.appendingPathComponent("time")
        let stream = session.appendingPathComponent("camera")
        let writer = try FrameStreamWriter(directory: stream)
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 2)
        for tick in 30...32 {
            try writer.append(
                buffer, time: CMTime(value: Int64(tick), timescale: 30), hostSeconds: Double(tick) / 30, effects: [:])
        }
        let header = TargetSession(
            sessionID: writer.sessionID, scenario: plan, displayName: "Display", widthPoints: 100,
            heightPoints: 100, topInsetPoints: 0, widthPixels: 200, heightPixels: 200, widthMillimeters: 100,
            heightMillimeters: 100, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let log = try TargetLog(directory: session, session: header)
        let target = plan.steps[0].target
        try log.append(TargetEvent(kind: .shown, hostSeconds: 1, target: target).testPresentation())
        try log.append(TargetEvent(kind: .ended, hostSeconds: 1.05, target: target).testPresentation())
        let context = RecordingContext(
            selector: "one camera", configuration: "hd", hostClock: true,
            started: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current)), seconds: 10,
            plannedTargets: plan.steps.count)
        try writer.close(targetsSHA256: log.close(), context: context)
        try checkReport(stream, folder: folder, plan: plan, day: day)
    }

    private func checkReport(_ stream: URL, folder: URL, plan: RecordingScenario, day: String) throws {
        let report = try RecordingReport.verify(stream, plan: plan, folder: folder)
        let result = try RecordingReport.read(folder, plan: plan, cameraID: "one camera")
        #expect(result.usable && result.frames == 3)
        #expect(result.stream == "time/camera")
        #expect(result.visits.first?.outcome == .ended)
        #expect(result.missing == Array(plan.steps.indices))
        #expect(throws: RecorderError.self) { try RecordingReport.read(folder, plan: plan, cameraID: "other") }
        #expect(throws: (any Error).self) { try RecordingReport.verify(stream, plan: plan, folder: folder) }
        try GuidedCatalog.finish(report, stream: stream, scenario: plan, day: day)
        try checkLibrary(folder: folder, stream: stream)
        let file = folder.appendingPathComponent("catalog.json")
        let data = try Data(contentsOf: file)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(json.first?["camera_key"] as? String == CameraModeKey.key("one camera"))
        #expect(json.first?["planned_targets"] as? Int == plan.steps.count)
        #expect(json.first?["path"] as? String == "time/camera")
        #expect(throws: (any Error).self) { try GuidedCatalog.finish(report, stream: stream, scenario: plan, day: day) }
    }

    private func checkForgedVisit(_ item: SessionDetail, file: URL) throws {
        let snapshot = try #require(item.report)
        var document = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var visits = try #require(document["visits"] as? [[String: Any]])
        visits[0]["outcome"] = "correct"
        visits[0]["correctAnswer"] = true
        visits[0]["eligible"] = 1
        document["visits"] = visits
        let forged = try JSONSerialization.data(withJSONObject: document)
        try forged.write(to: file)
        let edited = try #require(try SessionDetail.load(item.folder).report)
        #expect(edited.frames == snapshot.frames && edited.duration == snapshot.duration)
        #expect(edited.correct == 1)
        #expect(throws: RecorderError.self) { try item.verify() }
        #expect(try Data(contentsOf: file) == forged)
    }

    private func checkLibrary(folder: URL, stream: URL) throws {
        let root = folder.deletingLastPathComponent().deletingLastPathComponent()
        let other = folder.deletingLastPathComponent().appendingPathComponent("incomplete")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let rows = try LibrarySession.scan(root)
        #expect(rows.map(\.status) == [.partial, .invalid], "\(rows.map { $0.problem })")
        #expect(rows.first?.frames == 3)
        let item = try SessionDetail.load(folder)
        #expect(item.stream.path == stream.path)
        try GazeCalibrationTests.profileArguments(item)
        #expect(try item.verify().message.contains("Verified 3 frames"))
        let file = folder.appendingPathComponent(RecordingReport.filename)
        let direct = stream.deletingLastPathComponent().appendingPathComponent(RecordingReport.filename)
        let contents = try String(contentsOf: file, encoding: .utf8)
        try checkForgedVisit(item, file: file)
        try FileManager.default.removeItem(at: file)
        #expect(try item.verify().detail.row.status == .unknown)
        try contents.replacing("time\\/camera", with: "camera").replacing("time/camera", with: "camera")
            .write(to: direct, atomically: true, encoding: .utf8)
        #expect(try item.verify().detail.row.status == .partial)
        try Data("{}".utf8).write(to: file)
        #expect(try SessionDetail.load(folder).row.status == .invalid)
        #expect(throws: RecorderError.self) { try item.verify() }
        try FileManager.default.removeItem(at: file)
        let frames = stream.appendingPathComponent(FrameStreamWriter.framesFile)
        try Data([0]).write(to: frames)
        #expect(throws: (any Error).self) { try item.verify() }
        try FileManager.default.removeItem(at: frames)
        try FileManager.default.createSymbolicLink(at: frames, withDestinationURL: direct)
        #expect(throws: RecorderError.self) { try SessionDetail.load(folder) }
    }
}

@MainActor
struct RecordingDraftTests {
    @Test func backPreservesDraft() throws {
        let wizard = RecordingWizard()
        wizard.continueSetup(cameraID: "", next: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("data")
        wizard.setup.root = root
        wizard.setup.cameraID = "selected"
        wizard.setup.format = "1920x1080:2"
        wizard.setup.seconds = "215"
        wizard.setup.lighting = "side"
        wizard.setup.distance = "600"
        wizard.setup.zoom = "1"
        wizard.setup.corners = "0,0,0,1,0,0,0,1,0"
        wizard.setup.profile = root.appendingPathComponent("profile.json")
        wizard.setup.recordScreen = true
        wizard.setup.microphone = true
        wizard.setup.systemAudio = true
        let arguments = wizard.setup.launch(folder: root, day: "2026-12-18")
        let bytes = try #require(wizard.setup.bytes)
        wizard.back()
        #expect(wizard.stage == .scenario && wizard.hasConfiguration)
        wizard.continueSetup(cameraID: "other", next: nil)
        #expect(wizard.stage == .setup)
        #expect(wizard.setup.root == root && wizard.setup.seconds == "215")
        #expect(wizard.setup.bytes == bytes)
        #expect(wizard.setup.launch(folder: root, day: "2026-12-18") == arguments)
        wizard.newSession()
        #expect(!wizard.hasDraft && wizard.stage == .scenario)
        #expect(wizard.setup.root == root && wizard.setup.metadata.isEmpty)
        #expect(wizard.setup.sources.isEmpty && !wizard.setup.recordScreen)
        #expect(wizard.setup.cameraID.isEmpty && wizard.setup.customSeconds == nil)
    }

    @Test func durationFollowsPlanUntilEdited() {
        let wizard = RecordingWizard()
        wizard.editPlan(SessionPlan(seed: 42))
        #expect(wizard.hasDraft && !wizard.hasConfiguration)
        wizard.continueSetup(cameraID: "", next: nil)
        wizard.setup.reportSeconds = 240
        wizard.back()
        wizard.continueSetup(cameraID: "", next: nil)
        let original = wizard.setup.seconds
        #expect(original == "240")
        wizard.back()
        wizard.editPlan(SessionPlan(seed: 42, rounds: 2))
        wizard.continueSetup(cameraID: "", next: nil)
        #expect(wizard.setup.reportSeconds == nil)
        #expect(wizard.setup.seconds != original && wizard.setup.validDuration)
        for input in ["1", "", "86401", "abc"] {
            wizard.setup.seconds = input
            wizard.back()
            wizard.editPlan(SessionPlan(seed: 43, rounds: 3))
            wizard.continueSetup(cameraID: "", next: nil)
            #expect(wizard.setup.seconds == input && !wizard.setup.validDuration)
        }
        wizard.setup.customSeconds = nil
        #expect(wizard.setup.seconds == String(wizard.setup.plan.suggestedSeconds))
        #expect(wizard.setup.validDuration)
    }

    @Test func discardRestoresInitialPlan() {
        let wizard = RecordingWizard()
        wizard.editPlan(SessionPlan(seed: 19, rounds: 3))
        wizard.continueSetup(cameraID: "", next: nil)
        wizard.setup.microphone = true
        wizard.back()
        wizard.newSession(resetPlan: true)
        #expect(!wizard.hasDraft && !wizard.setup.microphone)
        #expect(wizard.setup.plan.options == SessionPlan().options)
    }

    @Test func repeatKeepsSubsetAndRequiresConsent() {
        let wizard = RecordingWizard()
        let plan = SessionPlan(split: "evaluator", seed: 47, sourceSteps: [0, 2])
        wizard.configure(plan, cameraID: "", next: nil)
        wizard.back()
        wizard.continueSetup(cameraID: "", next: nil)
        #expect(wizard.setup.plan.options == plan.options)
        #expect(wizard.setup.plan.scenario?.steps.count == 2)
        wizard.setup.recordScreen = true
        wizard.setup.microphone = true
        wizard.setup.systemAudio = true
        wizard.setup.seconds = "215"
        wizard.setup.profileDigest = "previous"
        wizard.setup.lighting = "daylight"
        wizard.setup.prepareRepeat([2])
        #expect(wizard.setup.plan.sourceSteps == [2] && wizard.setup.lighting == "daylight")
        #expect(wizard.setup.customSeconds == nil && wizard.setup.profileDigest == nil)
        #expect(wizard.setup.sources.isEmpty && !wizard.setup.recordScreen)
        wizard.newSession()
        #expect(wizard.setup.plan.sourceSteps == nil)
    }
}
