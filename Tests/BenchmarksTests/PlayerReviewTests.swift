import CoreMedia
import Foundation
import Testing

@Suite("Player frame review")
struct PlayerReviewTests {
    @Test(arguments: [false, true]) func verifiedSteps(paired: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appendingPathComponent("data")
        let stream = session.appendingPathComponent("stream", isDirectory: true)
        let writer = try FrameStreamWriter(directory: stream)
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 8)
        for tick in 30...99 {
            try writer.append(
                buffer, time: CMTime(value: Int64(tick), timescale: 30),
                hostSeconds: Double(tick) / 30 + 0.015, effects: [:])
        }
        let plan = try RecordingScenario.make(name: .grid, seed: 1, split: "train", rounds: 1, sourceSteps: [4, 9])
        let header = TargetSession(
            sessionID: writer.sessionID, scenario: plan, displayName: "Test",
            widthPoints: 100, heightPoints: 100, topInsetPoints: 0, widthPixels: 2560, heightPixels: 1440,
            widthMillimeters: 100, heightMillimeters: 100, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let log = try TargetLog(directory: session, session: header)
        try writeSteps(plan, log: log)
        var context = RecordingContext(
            selector: "test", configuration: "hd", hostClock: true, started: "test",
            seconds: 3, plannedTargets: 2, synthetic: true)
        if paired { context.screen = try screen(stream, session: writer.sessionID) }
        try writer.close(targetsSHA256: log.close(), context: context)
        let timeline = try RecordedVideo(directory: stream).timeline
        #expect(timeline.captureUsable)
        #expect(timeline.targets.map(\.visit.sourceIndex) == [4, 9])
        #expect(timeline.targets[0].range == 0..<24)
        #expect(timeline.targets[0].eligible == 9..<24)
        #expect(timeline.visit(at: 23)?.visit.outcome == .correct)
        #expect(timeline.visit(at: 24) == nil)
        #expect(timeline.visit(at: 48)?.visit.outcome == .wrong)
        #expect(timeline.targets[1].eligible.isEmpty)
        #expect(timeline.visit(at: 69) == nil)
        try await checkGaze(stream, id: writer.sessionID, paired: paired)
        if paired { try checkScreen(stream) }
    }

    private func screen(_ stream: URL, session: UUID) throws -> ScreenTrack {
        let sink = try RecordingSink(
            directory: stream.appendingPathComponent(ScreenTrack.folder),
            window: RecordingWindow(start: 0, seconds: 4), sessionID: session)
        let buffer = try LocalBuffers(size: .hd).take()
        for tick in [28, 38, 85] {
            try SyntheticSource.paint(buffer, token: UInt32(tick))
            sink.enqueue(
                buffer, time: CMTime(value: Int64(tick), timescale: 30),
                arrival: Double(tick + 5) / 30, effects: [:])
        }
        let end = try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        return ScreenTrack(pixels: [2560, 1440], indexSHA256: end.indexSHA256)
    }

    private func checkScreen(_ stream: URL) throws {
        let video = try RecordedVideo(directory: stream)
        #expect([0, 7, 8, 54, 55, 69, 1].map { video.screenEntry($0)?.index } == [0, 0, 1, 1, 2, 2, 0])
        let metadata = try #require(video.timeline.metadata)
        let mismatch = ScreenTrack(pixels: [2560, 1440], indexSHA256: String(repeating: "0", count: 64))
        #expect(throws: RecorderError.self) {
            try mismatch.verify(in: stream, camera: metadata, first: video.entry(0), display: [2560, 1440]) { _ in }
        }
        let folder = stream.appendingPathComponent(ScreenTrack.folder)
        let pixels = folder.appendingPathComponent(FrameStreamWriter.framesFile)
        var data = try Data(contentsOf: pixels)
        data[0] ^= 1
        try data.write(to: pixels)
        #expect(throws: RecorderError.self) { try FrameStreamReader(directory: stream).verify() }
        try FileManager.default.removeItem(at: pixels)
        #expect(throws: (any Error).self) { try RecordedVideo(directory: stream) }
    }

    @MainActor private func checkGaze(_ stream: URL, id: UUID, paired: Bool) async throws {
        let model = PlayerModel()
        defer { model.close() }
        model.open(stream)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        func wait(_ index: Int) async throws {
            while model.frame?.index != index {
                guard model.error == nil, ContinuousClock.now < deadline else {
                    throw LocalFailure(model.error ?? "Timed out at frame \(index).")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        try await wait(0)
        let timeline = try #require(model.timeline)
        let wrong = try gazeReport(id: id, key: "other")
        await #expect(throws: LocalFailure.self) { try await PlayerGaze.load(wrong, timeline: timeline, screen: nil) }
        let report = try await linkedReport(stream, timeline: timeline, id: id, paired: paired)
        let track = try await PlayerGaze.load(report, timeline: timeline, screen: nil)
        #expect(track.onDisplay == paired)
        #expect((model.frame?.display != nil) == paired)
        model.attach(track)
        model.seek(40)
        model.repeatRange(7..<8)
        try await wait(7)
        let sample = model.gaze?.snapshot(frame: model.index, eye: .binocular, seconds: 2)
        #expect(sample?.time == 7.0 / 30)
        #expect(sample?.points.count == 8)
        if paired {
            let video = try #require(model.videoSource())
            let output = stream.deletingLastPathComponent().appendingPathComponent("single.mp4")
            try await video.save(.init(clip: true), to: output) { _ in }
            let decoded = try await MovieVideo(url: output)
            #expect(decoded.timeline.times == [.zero])
            #expect(try await decoded.image(0).extent.width == 1280)
        }
        model.open(stream)
        #expect(model.gaze == nil)
        try await wait(0)
        model.attach(track)
        #expect(model.gaze == nil)
    }

    private func linkedReport(_ stream: URL, timeline: PlayerTimeline, id: UUID, paired: Bool) async throws
        -> AccuracyReport
    {
        let camera = try #require(timeline.metadata)
        let url = stream.deletingLastPathComponent().appendingPathComponent("accuracy-\(UUID().uuidString).json")
        let report = try gazeReport(id: id, key: camera.mode.cameraKey, output: url)
        try ScreenReport.save(report, output: url, cameras: [camera])
        let loaded = try await ScreenReport.lookup(stream: stream, session: id)
        #expect((loaded != nil) == paired)
        #expect(try await ScreenReport.lookup(stream: stream, session: UUID()) == nil)
        if paired {
            try FileManager.default.removeItem(at: url)
            await #expect(throws: (any Error).self) { try await ScreenReport.lookup(stream: stream, session: id) }
        }
        return loaded ?? report
    }

    private func gazeReport(id: UUID, key: String, output: URL? = nil) throws -> AccuracyReport {
        let group = #"{"eligible_frames":0,"left":{"frames":0},"right":{"frames":0},"binocular":{"frames":0}}"#
        let trace = (0..<70).map { i in
            #"{"time":\#(Double(i) / 30),"reset":false,"left":[0.4,0.2],"right":[0.6,0.2]}"#
        }.joined(separator: ",")
        let json = """
            {"instrument":false,"camera":"\(key)","display_pixels":[2560,1440],"pooled":\(group),
            "fit":{"day":"2026-01-01","session":"fit"},
            "sessions":[{"session":"\(id)","day":"2026-01-02","scenario":"grid","overall":\(group),
            "targets":[],"poses":{},"fixations":[],"gaze_events":{"frames":70,"paired":70,
            "duration":2.3,"items":[],"trace":[\(trace)]}}]}
            """
        if let output { try Data(json.utf8).write(to: output) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(AccuracyReport.self, from: Data(json.utf8))
        try report.validate()
        return report
    }

    private func writeSteps(_ plan: RecordingScenario, log: TargetLog) throws {
        let first = plan.steps[0].target
        let second = plan.steps[1].target
        try log.append(TargetEvent(kind: .shown, hostSeconds: 1, target: first).testPresentation())
        try log.append(
            TargetEvent(kind: .answered, hostSeconds: 1.8, target: first, answer: first.orientation).testPresentation())
        try log.append(TargetEvent(kind: .shown, hostSeconds: 2.6, target: second).testPresentation())
        try log.append(
            TargetEvent(
                kind: .answered, hostSeconds: 3.2, target: second,
                answer: second.orientation == .up ? .down : .up
            ).testPresentation())
    }

    @Test func timeSeek() throws {
        let times = [30, 31, 32, 40, 40, 41].map { CMTime(value: $0, timescale: 30) }
        let timeline = try PlayerTimeline(times: times, gaps: [times.count])
        #expect(timeline.gapIndices == [3, 4])
        #expect(timeline.nearest(to: -1) == 0)
        #expect(timeline.nearest(to: 0.1) == 2)
        #expect(timeline.nearest(to: 0.32) == 3)
        #expect(timeline.nearest(to: 100) == 5)
    }

    @Test func qualityIntervals() {
        var scan = ReviewScan()
        scan.append(.init())
        scan.append(.init(verdict: .review))
        scan.append(.init(verdict: .unreliable, faults: [.trackingLoss]))
        scan.append(.init(verdict: .unreliable, faults: [.trackingLoss]))
        scan.append(.init())
        #expect(scan.issues == [1, 2])
        #expect(scan.losses == [2])
        #expect(scan.transitions == [0, 1, 2, 4])
        #expect(scan.review == 1 && scan.unreliable == 2)
    }
}
