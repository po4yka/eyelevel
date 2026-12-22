import CoreMedia
import CoreVideo
import Foundation
import Testing

struct RecordingIntegrityTests {
    private let session = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var stream: URL { session.appendingPathComponent("camera") }

    private func appendFrame(_ writer: FrameStreamWriter, at time: Int64 = 1) throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        try writer.append(
            try #require(buffer), time: CMTime(value: time, timescale: 1), hostSeconds: Double(time), effects: [:])
    }

    private func log(_ id: UUID, at start: Double = 1) throws -> String {
        let header = TargetSession(
            sessionID: id, displayName: "Display", widthPoints: 100, heightPoints: 100,
            topInsetPoints: 0, widthPixels: 200, heightPixels: 200, widthMillimeters: 100, heightMillimeters: 100,
            symbolPoints: 28, captureTimestampsOnHostClock: true)
        let log = try TargetLog(directory: session, session: header)
        let target = FixationTarget(index: 0, x: 0.5, y: 0.5, orientation: .up)
        try log.append(TargetEvent(kind: .shown, hostSeconds: start, target: target).testPresentation())
        try log.append(
            TargetEvent(kind: .answered, hostSeconds: start + 1, target: target, answer: .up).testPresentation())
        return try log.close()
    }

    @Test func boundCameraMetadata() throws {
        defer { try? FileManager.default.removeItem(at: session) }
        let writer = try FrameStreamWriter(directory: stream)
        try appendFrame(writer)
        try appendFrame(writer, at: 2)
        var context = RecordingContext(
            selector: "private-selector", configuration: "test", hostClock: true,
            started: Date().formatted(.iso8601), seconds: 2)
        try context.configure(["--lighting", "daylight", "--distance-mm", "620", "--zoom-setting", "fixed"])
        try writer.close(context: context)
        let reader = FrameStreamReader(directory: stream)
        let metadata = try #require(reader.verify().metadata)
        #expect(metadata.mode.cameraKey == CameraModeKey.key("private-selector"))
        #expect(metadata.presentationFPS == 1)
        #expect(metadata.distanceMM == 620)
        let file = stream.appendingPathComponent(CameraMetadata.file)
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("private-selector".utf8)) == nil)
        try (raw + Data([32])).write(to: file)
        #expect(throws: RecorderError.self) { _ = try reader.verify() }
        try FileManager.default.removeItem(at: file)
        #expect(throws: RecorderError.self) { _ = try reader.verify() }
        #expect(throws: RecorderError.self) { try context.configure(["--distance-mm", "nan"]) }
    }

    @Test func targetOverlapUsesPTS() throws {
        defer { try? FileManager.default.removeItem(at: session) }
        let writer = try FrameStreamWriter(directory: stream)
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        try writer.append(try #require(buffer), time: CMTime(value: 1, timescale: 2), hostSeconds: 1.1, effects: [:])
        try writer.close(targetsSHA256: log(writer.sessionID))
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
    }

    @Test func targetBinding() throws {
        defer { try? FileManager.default.removeItem(at: session) }
        let writer = try FrameStreamWriter(directory: stream)
        try appendFrame(writer)
        try appendFrame(writer, at: 2)
        try writer.close(targetsSHA256: log(writer.sessionID))
        let reader = FrameStreamReader(directory: stream)
        #expect(try reader.verify().events?.last?.isCorrect == true)
        let file = session.appendingPathComponent(TargetLog.file)
        let changed = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: #""answer":"up""#, with: #""answer":"left""#)
        try Data(changed.utf8).write(to: file)
        #expect(try TargetLog.read(directory: session).events.last?.isCorrect == false)
        #expect(throws: RecorderError.self) { _ = try reader.verify() }
        try FileManager.default.removeItem(at: file)
        #expect(throws: (any Error).self) { _ = try reader.verify() }
    }

    @Test(arguments: ["foreign", "late", "unexpected", "backward"])
    func invalidSession(_ reason: String) throws {
        defer { try? FileManager.default.removeItem(at: session) }
        let writer = try FrameStreamWriter(directory: stream)
        try appendFrame(writer)
        if reason == "backward" {
            try writer.appendDrop(time: CMTime(value: 2, timescale: 3), reason: "late")
            try writer.close()
        } else {
            let digest = try log(reason == "foreign" ? UUID() : writer.sessionID, at: reason == "late" ? 50 : 1)
            try writer.close(targetsSHA256: reason == "unexpected" ? StreamEnd.noTargets : digest)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
    }

    @Test func interruptedRecording() throws {
        defer { try? FileManager.default.removeItem(at: session) }
        let sink = try RecordingSink(directory: stream, window: RecordingWindow(start: 0, seconds: 10))
        try appendFrame(sink.writer)
        #expect(sink.failure(.running) == nil)
        #expect(sink.failure(.interrupted) != nil)
        let status = CaptureMonitor.Status.failed("Disconnected")
        #expect(sink.failure(status) == "Disconnected")
        #expect(throws: RecorderError.self) {
            try sink.finish(status: status, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
        sink.store { throw CocoaError(.fileWriteOutOfSpace) }
        #expect(sink.failure(.running) != nil)
        sink.store { Issue.record("A storage error must stop all further writes") }
        #expect(throws: RecorderError.self) {
            try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: stream).verify() }
    }

    @Test func localStorage() throws {
        let local = session.appendingPathComponent("data/recordings")
        #expect(try RecordingLimits.directory(local.path).lastPathComponent == "recordings")
        #expect(throws: RecorderError.self) { _ = try RecordingLimits.directory(session.path) }
        #expect(throws: RecorderError.self) { try RecordingLimits.validate(local, volume: URLResourceValues()) }
        for path in ["Library/Mobile Documents", "Library/CloudStorage/Box", "OneDrive - Home", "Dropbox"] {
            let root = session.appendingPathComponent(path + "/data")
            #expect(throws: RecorderError.self) { _ = try RecordingLimits.directory(root.path) }
        }
    }

    @Test func recordingVolume() throws {
        let data = session.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        #expect(try RecordingLimits.dataFolder(data) == data)
        #expect(throws: RecorderError.self) { try RecordingLimits.dataFolder(session) }
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("Eyelevel").path))
        let missing = URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/Eyelevel/data")
        #expect(throws: RecorderError.self) { try RecordingLimits.directory(missing.path) }
        #expect(throws: RecorderError.self) { try RecordingSpace.available(missing) }
    }

    @Test func exclusiveMetadata() throws {
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: session) }
        let catalog = session.appendingPathComponent("catalog.json")
        try writeExclusiveRecordingFile(Data([1]), at: catalog)
        #expect(throws: RecorderError.self) { try writeExclusiveRecordingFile(Data([2]), at: catalog) }
        #expect(try Data(contentsOf: catalog) == Data([1]))
        let marker = session.appendingPathComponent("recording")
        try writeExclusiveRecordingFile(Data(), at: marker)
        #expect(try Data(contentsOf: marker).isEmpty)
    }

    @Test func displayChange() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let display = FixationDisplay(id: 1, frame: frame, topInset: 0, pixels: frame.size, modeID: 3)
        let changed = FixationDisplay(id: 1, frame: frame, topInset: 0, pixels: frame.size, modeID: 4)
        #expect(display.matches(display, windowDisplay: 1, windowFrame: frame))
        #expect(!display.matches(changed, windowDisplay: 1, windowFrame: frame))
        #expect(!display.matches(nil, windowDisplay: nil, windowFrame: frame))
        #expect(!display.matches(display, windowDisplay: 2, windowFrame: frame))
        #expect(!display.matches(display, windowDisplay: 1, windowFrame: .zero))
    }
}
