import CoreMedia
import Foundation
import Testing

@Suite("Player frame review")
struct PlayerReviewTests {
    @Test func verifiedSteps() async throws {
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
            widthPoints: 100, heightPoints: 100, topInsetPoints: 0, widthPixels: 200, heightPixels: 200,
            widthMillimeters: 100, heightMillimeters: 100, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let log = try TargetLog(directory: session, session: header)
        try writeSteps(plan, log: log)
        let context = RecordingContext(
            selector: "test", configuration: "hd", hostClock: true, started: "test",
            seconds: 3, plannedTargets: 2, synthetic: true)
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
        try await checkGaze(stream, id: writer.sessionID)
    }

    @MainActor private func checkGaze(_ stream: URL, id: UUID) async throws {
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
        let report = try gazeReport(id: id, key: CameraModeKey.key("test"))
        let track = try await PlayerGaze.load(report, timeline: timeline, screen: nil)
        model.attach(track)
        model.seek(40)
        model.repeatRange(7..<8)
        try await wait(7)
        let sample = model.gaze?.snapshot(frame: model.index, eye: .binocular, seconds: 2)
        #expect(sample?.time == 7.0 / 30)
        #expect(sample?.points.count == 8)
        model.open(stream)
        #expect(model.gaze == nil)
        try await wait(0)
        model.attach(track)
        #expect(model.gaze == nil)
    }

    private func gazeReport(id: UUID, key: String) throws -> AccuracyReport {
        let group = #"{"eligible_frames":0,"left":{"frames":0},"right":{"frames":0},"binocular":{"frames":0}}"#
        let trace = (0..<70).map { i in
            #"{"time":\#(Double(i) / 30),"reset":false,"left":[0.4,0.2],"right":[0.6,0.2]}"#
        }.joined(separator: ",")
        let json = """
            {"instrument":false,"camera":"\(key)","display_pixels":[200,200],"pooled":\(group),
            "fit":{"day":"2026-01-01","session":"fit"},
            "sessions":[{"session":"\(id)","day":"2026-01-02","scenario":"grid","overall":\(group),
            "targets":[],"poses":{},"fixations":[],"gaze_events":{"frames":70,"paired":70,
            "duration":2.3,"items":[],"trace":[\(trace)]}}]}
            """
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
