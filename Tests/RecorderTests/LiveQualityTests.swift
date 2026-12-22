import CoreImage
import CoreMedia
import CoreVideo
import SwiftUI
import Testing

struct LiveQualityTests {
    private func black() throws -> CVPixelBuffer {
        let buffer = try LocalBuffers(size: .hd).take()
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for index in 0..<2 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, index))
            let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, index) * CVPixelBufferGetHeightOfPlane(buffer, index)
            memset(base, index == 0 ? 16 : 128, count)
        }
        return buffer
    }

    @Test func analyzeImmutableSampleWithoutCamera() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pair = try QualityChannel.pair()
        let monitor = LiveRecordingQuality(split: "train", channel: pair.recorder)
        let worker = Task.detached {
            await pair.host.serve(folder: folder.deletingLastPathComponent().deletingLastPathComponent())
        }
        defer { worker.cancel() }
        let sink = try RecordingSink(
            directory: folder, window: .init(start: hostSeconds(), seconds: 30), monitor: monitor)
        let image = try black()
        sink.enqueue(image, time: .zero, arrival: hostSeconds(), effects: [:])
        try SyntheticSource.paint(image, token: 18)
        sink.drain()
        for _ in 0..<250 where monitor.snapshot().inspected == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let state = monitor.snapshot()
        #expect(state.frames == 1 && state.inspected == 1)
        worker.cancel()
        let lighting = await worker.value
        #expect(lighting[.scene]?.count == 1 && lighting.count(.dark) == 1)
        #expect(lighting[.face] == nil && state.brightness == 0)
        #expect(state.sample == .dark && state.warnings == 1)
        #expect((state.free ?? 0) >= RecordingSpace.reserve)
        sink.enqueue(image, time: CMTime(value: 1, timescale: 30), arrival: hostSeconds(), effects: [:])
        try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        let report = try FrameStreamReader(directory: folder).verify()
        #expect(report.usable && report.frames == 2)
    }

    @Test func visionOnGeneratedFrame() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try black()
        try SyntheticSource.paint(image, token: 10)
        let input = try RecordingFrame(image, time: .zero, arrival: 0, effects: [:])
        let writer = try FrameStreamWriter(directory: folder)
        let stored = try writer.append(input)
        let request = QualityChannel.Request(directory: folder, frame: stored)
        let base = folder.deletingLastPathComponent().deletingLastPathComponent()
        let result = try await LiveEyeCheck.inspect(request, in: base, context: CIContext())
        #expect(result.check == .missing)
        #expect(result.lighting?.values[.scene] != nil)
        let file = folder.appendingPathComponent(FrameStreamWriter.framesFile)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.close()
        await #expect(throws: RecorderError.self) {
            try await LiveEyeCheck.inspect(request, in: base, context: CIContext())
        }
    }

    @Test func skipAnalysisUnderLoad() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pair = try QualityChannel.pair()
        let monitor = LiveRecordingQuality(split: "train", channel: pair.recorder)
        let sink = try RecordingSink(
            directory: folder, window: .init(start: 0, seconds: 30),
            limit: RecordingSink.minimumCharge * 2, monitor: monitor)
        sink.enqueue(try black(), time: .zero, arrival: hostSeconds(), effects: [:])
        sink.drain()
        let state = monitor.snapshot()
        #expect(state.queueFraction > 0.5 && state.inspected == 0 && state.frames == 1)
        #expect(sink.error == nil)
        #expect(pair.host.read(QualityChannel.Request.self) == nil)
    }

    @Test func compareWithVerification() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pair = try QualityChannel.pair()
        let monitor = LiveRecordingQuality(split: "test", channel: pair.recorder)
        let sink = try RecordingSink(directory: folder, window: .init(start: 0, seconds: 30), monitor: monitor)
        let image = try black()
        for index in 0...30 {
            sink.enqueue(image, time: CMTime(value: Int64(index), timescale: 30), arrival: hostSeconds(), effects: [:])
            sink.drain()
        }
        let steady = monitor.snapshot()
        #expect(steady.fps == 30 && steady.frames == 31 && steady.gaps == 0)
        #expect(!steady.checkImages && steady.inspected == 0)
        #expect(pair.host.read(QualityChannel.Request.self) == nil)
        sink.enqueueDrop(time: CMTime(value: 31, timescale: 30), reason: "test")
        sink.enqueue(image, time: CMTime(value: 32, timescale: 30), arrival: hostSeconds(), effects: ["effect": true])
        try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        let final = monitor.snapshot()
        let report = try FrameStreamReader(directory: folder).verify()
        #expect(report.intact && !report.usable)
        #expect(final.dropped == 1 && final.gaps == 1 && final.changes == 1)
        #expect(report.dropped == final.dropped && report.quality.gaps == final.gaps)
        #expect(report.quality.changes == final.changes && report.frames == final.frames)
        #expect(final.problem(now: hostSeconds(), start: 0)?.contains("discontinuity") == true)
    }

    @Test func storageAndFreshness() {
        var state = LiveQualityState(checkImages: true)
        #expect(state.problem(now: 0.5, start: 0) == nil)
        #expect(state.problem(now: 1, start: 0)?.contains("recent") == true)
        state.arrival = 1
        state.free = RecordingSpace.reserve
        #expect(state.problem(now: 1, start: 0)?.contains("disk") == true)
        state.free = nil
        state.queueFraction = 0.8
        #expect(state.problem(now: 1, start: 0)?.contains("behind") == true)
        state.queueFraction = 0
        state.delay = 0.3
        #expect(state.problem(now: 1, start: 0)?.contains("behind") == true)
        state.observe(.eyes, at: 0)
        state.observe(.eyes, at: 1)
        state.observe(.eyes, at: 1)
        #expect(state.streak == 2)
        #expect(state.current(at: 3) == nil)
        state.observe(.eyes, at: 3)
        #expect(state.streak == 1)
        state.observe(.unavailable, at: 4)
        #expect(state.streak == 0 && state.current(at: 4) == .unavailable)
    }

    @Test func warnOnlyBetweenSteps() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1)
        var prompt = QualityPrompt()
        var state = LiveQualityState(checkImages: true)
        state.arrival = 1
        var session = FixationSession(targets: [], start: 0, scenario: plan)
        session.resume(at: 0)
        let shown = session.tick(at: 0.8)
        let target = try #require(shown)
        state.observe(.missing, at: 0)
        state.observe(.missing, at: 0.5)
        let transient = prompt.requestBreak(state, plan: plan, now: 1, start: 0, prompting: false)
        #expect(!transient)
        state.observe(.missing, at: 1)
        let stop = prompt.requestBreak(state, plan: plan, now: 1, start: 0, prompting: false)
        #expect(stop)
        if stop { session.pauseAfterStep() }
        #expect(session.prompt == nil && session.visible == target.target)
        #expect(session.answer(target.target.orientation, at: 1.2)?.isCorrect == true)
        #expect(session.prompt?.target.index == 1 && session.tick(at: 2) == nil)
        prompt.resume()
        let duplicate = prompt.requestBreak(state, plan: plan, now: 1.3, start: 0, prompting: false)
        #expect(!duplicate)
        state.observe(.clear, at: 1.5)
        let recovered = prompt.requestBreak(state, plan: plan, now: 1.5, start: 0, prompting: false)
        #expect(!recovered)
        for time in [2.0, 2.5, 3] { state.observe(.missing, at: time) }
        state.arrival = 3
        let recurring = prompt.requestBreak(state, plan: plan, now: 3, start: 0, prompting: false)
        #expect(recurring)
    }

    @Test func preservePlannedActions() throws {
        var state = LiveQualityState(checkImages: true)
        state.arrival = 1
        for time in [0, 0.5, 1] { state.observe(.eyes, at: time) }
        for (name, split) in [
            (RecordingScenario.Name.eyelids, "train"), (.occlusions, "train"),
            (.pilot, "validation"), (.grid, "test"), (.fine, "evaluator"),
        ] {
            let plan = try RecordingScenario.make(name: name, seed: 1, split: split, rounds: 1)
            var prompt = QualityPrompt()
            let paused = prompt.requestBreak(state, plan: plan, now: 1, start: 0, prompting: false)
            #expect(!paused)
        }
    }

    @Test @MainActor func livePanelLayout() throws {
        _ = NSApplication.shared
        let view = FixationView(frame: NSRect(x: 0, y: 0, width: 800, height: 520))
        view.install(CALayer())
        view.onPause = {}
        let window = RecordingWindow(start: 0, seconds: 180)
        let plan = try RecordingScenario.make(name: .grid, seed: 1, split: "train", rounds: 1)
        let step = try #require(plan.steps.first)
        var state = LiveQualityState(checkImages: true)
        state.arrival = 20
        state.fps = 30
        state.frames = 601
        state.free = 80 * RecordingSpace.reserve
        state.delay = 0.012
        state.queueFraction = 0.06
        state.observe(.clear, at: 19)
        state.observe(.dark, at: 20, brightness: 12)
        var prompt = QualityPrompt()
        let initial = prompt.due(at: 20, entering: true)
        #expect(initial)
        let throttled = prompt.due(at: 20.1, entering: false)
        #expect(!throttled)
        let panel = prompt.panel(state, window: window, now: 20, plan: plan)
        view.prompt(step, plan: plan, recording: true, panel: panel)
        #expect(view.bounds.contains(view.guide.frame))
        let displayed = try #require(view.guide.rootView.prompt?.quality)
        #expect(view.guide.rootView.prompt?.canRest == true)
        let content = view.guide.rootView.frame(width: 800, height: 520)
        let rendered = try #require(ImageRenderer(content: content).cgImage)
        #expect(rendered.width == 800 && rendered.height == 520)
        #expect(displayed.details.contains("30.0 fps") && displayed.title.contains("Too dark"))
        #expect(panel.details.contains("12/255"))
        let expired = prompt.panel(state, window: window, now: 23, plan: plan)
        #expect(!expired.details.contains("12/255"))
        #expect(panel.warning && view.guide.rootView.prompt?.step == step)
        view.prompt(step, plan: plan, recording: false)
        #expect(view.guide.rootView.prompt?.quality == nil && view.guide.rootView.prompt?.canRest == false)
        let test = prompt.panel(LiveQualityState(checkImages: false), window: window, now: 0, plan: plan)
        #expect(test.details.contains("Image checks off"))
    }
}

extension LiveQualityTests {
    @Test func channelIsolation() throws {
        let process = Process()
        let host = try QualityChannel.attach(to: process, split: "train", budget: 60)
        #expect(host != nil && process.environment?[QualityChannel.key] == "1")
        #expect(process.environment?["EYELEVEL_REST_SECONDS"] == "60")
        let final = Process()
        let testChannel = try QualityChannel.attach(to: final, split: "test", budget: 90)
        #expect(testChannel == nil && final.environment?[QualityChannel.key] == nil)
        #expect(final.environment?["EYELEVEL_REST_SECONDS"] == "90")
        let pair = try QualityChannel.pair()
        #expect(!pair.host.write(String(repeating: "a", count: 3000)))
        #expect(pair.recorder.read(String.self) == nil)
    }

    @Test func ignoreForeignAndDuplicateReplies() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pair = try QualityChannel.pair()
        let monitor = LiveRecordingQuality(split: "train", channel: pair.recorder)
        let sink = try RecordingSink(directory: folder, window: .init(start: 0, seconds: 30), monitor: monitor)
        let image = try black()
        sink.enqueue(image, time: .zero, arrival: hostSeconds(), effects: [:])
        sink.drain()
        let request = try #require(pair.host.read(QualityChannel.Request.self))
        #expect(request.frame.index == 0 && request.frame.attachments.isEmpty)
        #expect(pair.host.write(QualityChannel.Reply(index: 1, check: .eyes)))
        #expect(monitor.snapshot().inspected == 0)
        #expect(pair.host.write(QualityChannel.Reply(index: 0, check: .clear)))
        #expect(monitor.snapshot().sample == .clear)
        #expect(pair.host.write(QualityChannel.Reply(index: 0, check: .eyes)))
        #expect(monitor.snapshot().inspected == 1 && monitor.snapshot().sample == .clear)
    }
}
