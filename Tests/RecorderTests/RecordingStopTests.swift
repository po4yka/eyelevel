import CoreMedia
import CoreVideo
import Foundation
import Testing

struct RecordingStopTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var stream: URL { folder.appendingPathComponent("camera") }
    private var context: RecordingContext {
        RecordingContext(
            selector: "test", configuration: "synthetic", hostClock: true,
            started: Date().formatted(.iso8601), seconds: 20, plannedTargets: 2, synthetic: true)
    }

    private func makeLog(_ id: UUID) throws -> TargetLog {
        try TargetLog(
            directory: folder,
            session: TargetSession(
                sessionID: id, displayName: "Display", widthPoints: 100, heightPoints: 100, topInsetPoints: 0,
                widthPixels: 100, heightPixels: 100, widthMillimeters: 100, heightMillimeters: 100,
                symbolPoints: 28, captureTimestampsOnHostClock: true))
    }

    private func makeSink(_ window: RecordingWindow) throws -> RecordingSink {
        let sink = try RecordingSink(directory: stream, window: window)
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        let image = try #require(buffer)
        for index in 300...339 {
            let time = CMTime(value: Int64(index), timescale: 30)
            try sink.writer.append(image, time: time, hostSeconds: time.seconds + 0.075, effects: [:])
        }
        return sink
    }

    private func events(
        _ log: TargetLog, onset: Double, cutoff: Double, removal: TargetEvent.Kind = .ended
    ) throws {
        let targets = (0...1).map { FixationTarget(index: $0, x: 0.5, y: 0.5, orientation: .left) }
        var session = FixationSession(targets: targets, start: 9)
        let firstEvent = session.tick(at: 10.03)
        let first = try #require(firstEvent).testPresentation()
        try log.append(first)
        session.presented(first, at: 10.03)
        let answerEvent = session.answer(.left, at: 10.45)
        let answer = try #require(answerEvent).testPresentation()
        try log.append(answer)
        session.presented(answer, at: 10.45)
        let nextEvent = session.tick(at: 11.29)
        let next = try #require(nextEvent)
        let show = try TargetSubmission(event: next, requested: 11.29).confirmed(at: onset, received: onset + 0.001)
        try log.append(show)
        session.presented(show, at: onset)
        let stopEvent: TargetEvent?
        switch removal {
        case .answered: stopEvent = session.answer(.left, at: 11.34)
        case .interrupted: stopEvent = session.interrupt(at: 11.34)
        default: stopEvent = session.finish(at: 11.41, cutoff: cutoff)
        }
        let stop = try #require(stopEvent)
        try log.append(stop.testPresentation())
    }

    @Test(arguments: [11.3, 11.301, 11.39])
    func terminalCutoff(onset: Double) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = RecordingWindow(start: 10, seconds: 20)
        let sink = try makeSink(window)
        window.stop(at: 11.38)
        let log = try makeLog(sink.writer.sessionID)
        try events(log, onset: onset, cutoff: window.deadline)
        let shutdown = RecordingShutdown(sink: sink, screen: nil, audio: nil)
        try shutdown.finish(status: .running, failure: nil, log: log, context: context)
        let report = try FrameStreamReader(directory: stream).verify()
        #expect(report.usable && report.frames == 40)
        let verified = try #require(report.events)
        var scan = VisitScan(plan: nil, events: verified)
        for index in 300...339 { scan.observe(Double(index) / 30) }
        let visits = scan.finish()
        #expect(visits.map(\.outcome) == [.correct, .ended])
        #expect(visits[0].eligible > 0 && visits[1].eligible == 0)
        #expect(visits[1].frames == (onset == 11.3 ? 1 : 0))
        #expect(!window.contains(11.38) && !window.contains(11.41))
    }

    @Test(arguments: [TargetEvent.Kind.answered, .interrupted], [11.3, 11.301])
    func earlyRemoval(removal: TargetEvent.Kind, onset: Double) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = RecordingWindow(start: 10, seconds: 20)
        let sink = try makeSink(window)
        window.stop(at: 11.38)
        let log = try makeLog(sink.writer.sessionID)
        try events(log, onset: onset, cutoff: window.deadline, removal: removal)
        let shutdown = RecordingShutdown(sink: sink, screen: nil, audio: nil)
        try shutdown.finish(status: .running, failure: nil, log: log, context: context)
        let report = try FrameStreamReader(directory: stream).verify()
        #expect(report.usable && report.frames == 40)
        let verified = try #require(report.events)
        #expect(verified[1].captureCutoffSeconds == nil)
        #expect(verified[3].kind == removal && verified[3].hostSeconds == 11.34)
        #expect(verified[3].captureCutoffSeconds == (onset > 11.3 ? 11.38 : nil))
        var scan = VisitScan(plan: nil, events: verified)
        for index in 300...339 { scan.observe(Double(index) / 30) }
        let visits = scan.finish()
        #expect(visits[0].outcome == .correct && visits[0].eligible > 0)
        #expect(visits[1].outcome == (removal == .answered ? .tooShort : .interrupted))
        #expect(visits[1].eligible == 0 && visits[1].frames == (onset > 11.3 ? 0 : 1))
    }

    @Test(arguments: [11.29, 11.375, 11.42])
    func invalidCutoff(cutoff: Double) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try makeSink(RecordingWindow(start: 10, seconds: 20))
        let log = try makeLog(sink.writer.sessionID)
        try events(log, onset: 11.301, cutoff: cutoff)
        try sink.writer.close(targetsSHA256: log.close(), context: context)
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
    }

    @Test(arguments: ["capture", "audio", "log", "status"])
    func failureDoesNotSeal(source: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = RecordingWindow(start: 10, seconds: 20)
        let sink = try makeSink(window)
        let log = try makeLog(sink.writer.sessionID)
        if source == "log" { log.abort() }
        let audio =
            source == "audio" ? try AudioRecorder([.system], directory: stream, sink: sink, window: window) : nil
        let shutdown = RecordingShutdown(sink: sink, screen: nil, audio: audio)
        let drained = DispatchSemaphore(value: 0)
        sink.submit { { drained.signal() } }
        do {
            try shutdown.finish(
                status: source == "status" ? nil : .running,
                failure: source == "capture" ? "Capture failed" : nil, log: log, context: context)
            Issue.record("A failed recording must stop.")
        } catch {
            if source == "capture" { #expect(error.localizedDescription.contains("Capture failed")) }
        }
        #expect(drained.wait(timeout: .now()) == .success)
        #expect(throws: RecorderError.self) { _ = try TargetLog.read(directory: folder) }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
    }

    @Test func keyClock() {
        var times = [20.0, 20.05, 20.05, 20.05].makeIterator()
        let converted = TargetTiming.keyTime(19.8, host: { times.next() ?? .nan }, uptime: { 20.05 })
        #expect(converted == 19.8)
        #expect(TargetTiming.keyTime(20.00001, host: { 20 }, uptime: { 20 }) == 20)
        #expect(TargetTiming.keyTime(21, host: { 20 }, uptime: { 20 }) == nil)
        #expect(TargetTiming.keyTime(.nan) == nil)
        #expect(TargetTiming.keyTime(-1) == nil)
    }
}
