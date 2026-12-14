@preconcurrency import AVFoundation
import Foundation

/// The launch modes of the recorder: `--record <directory> <seconds> [--targets <count>]` and `--verify <stream directory>`.
/// A recording has the face of the user. It runs only on this explicit command, and the directory must be one that Git ignores (DATA_AND_TRAINING.md section 1).
enum Recording {
    static func record(arguments: [String]) -> Never {
        guard arguments.count >= 2, let seconds = Double(arguments[1]), seconds > 0 else {
            print("usage: --record <directory> <seconds> [--targets <count>]")
            exit(2)
        }
        let all = CommandLine.arguments
        let targets = all.firstIndex(of: "--targets").map { Int(all.dropFirst($0 + 1).first ?? "") ?? 0 }
        // A wrong count must not give a recording without targets.
        if let targets, targets <= 0 {
            print("usage: --targets <count>")
            exit(2)
        }
        let granted = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                let camera = CameraCapture.cameras().first
            else { throw CaptureError.cameraNotFound }
            // A relative path would be relative to the directory of the launch, which is not the repository.
            guard arguments[0].hasPrefix("/") else {
                throw RecorderError.file("the directory must be an absolute path")
            }
            let name = Date().formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
            let session = URL(fileURLWithPath: arguments[0], isDirectory: true).appendingPathComponent(name)
            let run = try RecordingRun(camera: camera, session: session)
            if let targets { FixationRecording.run(run, session: session, targets: targets, seconds: seconds) }
            Thread.sleep(forTimeInterval: seconds)
            end(run)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    static func verify(arguments: [String]) -> Never {
        guard let path = arguments.first else {
            print("usage: --verify <stream directory>")
            exit(2)
        }
        finish(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Stops the recording, prints its report, runs the bit-exact test, and ends the process.
    static func end(_ run: RecordingRun) -> Never {
        do {
            print(try run.stop())
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        finish(run.stream)
    }

    /// The faults of the target log of the session of a stream. A session without targets has no log and no fault.
    private static func targetFaults(_ stream: URL) -> [String] {
        let session = stream.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: session.appendingPathComponent(TargetLog.file).path) else {
            return []
        }
        do {
            let events = try TargetLog.read(directory: session).events
            func count(_ test: (TargetEvent) -> Bool) -> Int { events.filter(test).count }
            print(
                "targets: shown \(count { $0.kind == .shown }), correct answers \(count { $0.kind == .answered && $0.isCorrect }), "
                    + "wrong answers \(count { $0.kind == .answered && !$0.isCorrect }), without an answer \(count { $0.kind == .timeout || $0.kind == .ended }), "
                    + "interrupted \(count { $0.kind == .interrupted })"
            )
            return []
        } catch {
            return [error.localizedDescription]
        }
    }

    /// Runs the bit-exact test on a stream and ends the process.
    private static func finish(_ stream: URL) -> Never {
        do {
            let reader = try FrameStreamReader(directory: stream)
            let failed = reader.framesThatFailVerification()
            let faults = reader.structureFaults() + targetFaults(stream)
            for fault in faults { print("stream fault: \(fault)") }
            print(
                "bit-exact test: \(reader.frames.count) frames, \(failed.count) with a difference \(failed.prefix(10))")
            print(failed.isEmpty && faults.isEmpty && !reader.frames.isEmpty ? "PASS" : "FAIL")
            exit(failed.isEmpty && faults.isEmpty && !reader.frames.isEmpty ? 0 : 1)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}

/// One recording of one camera, from the start of the capture to its report. Only the main thread uses it.
final class RecordingRun: @unchecked Sendable {
    let stream: URL
    private let camera: CameraChoice
    private let sink: RecordingSink
    private let capture: CameraCapture
    private let start: Double

    var usesHostClock: Bool { capture.usesHostClock }

    init(camera: CameraChoice, session: URL) throws {
        self.camera = camera
        stream = session.appendingPathComponent(
            String(camera.name.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : "-" }))
        let sink = try RecordingSink(directory: stream)
        let capture = CameraCapture(onFrame: { sink.frame($0) }, onDrop: { sink.drop($0) })
        sink.effects = { capture.effects }
        try capture.start(cameraID: camera.id)
        (self.sink, self.capture, start) = (sink, capture, hostSeconds())
    }

    /// Stops the capture, closes the stream, and gives the report.
    func stop() throws -> String {
        // `stop` returns after the last callback, so the sink has no other user from here.
        capture.stop()
        let elapsed = hostSeconds() - start
        let writer = sink.writer
        // A recording that stopped at an error gets no end record, so the bit-exact test fails for it later too.
        if let error = sink.error { throw error }
        try writer.close()
        let megabyte = 1_048_576.0
        func percentile(_ value: Double) -> Double {
            (FrameStatistics.percentile(sink.appendSeconds, value) ?? 0) * 1000
        }
        return [
            "RECORDED \(camera.name) to \(stream.path)",
            String(
                format: "frames %d in %.1f s, %.2f frames per second, dropped frames %d", writer.frames, elapsed,
                Double(writer.frames) / elapsed, writer.dropped),
            String(
                format: "raw %.1f MiB, stored %.1f MiB, ratio %.2f, %.1f MiB per second",
                Double(writer.rawBytes) / megabyte, Double(writer.storedBytes) / megabyte,
                Double(writer.rawBytes) / Double(max(writer.storedBytes, 1)),
                Double(writer.storedBytes) / megabyte / elapsed),
            String(
                format: "store of one frame, ms: p50 / p95 / max %.2f / %.2f / %.2f", percentile(0.5), percentile(0.95),
                (sink.appendSeconds.max() ?? 0) * 1000),
        ].joined(separator: "\n")
    }
}

/// Stores each frame on the capture queue. Only that queue uses it until the capture stops.
private final class RecordingSink: @unchecked Sendable {
    let writer: FrameStreamWriter
    var effects: @Sendable () -> [String: Bool] = { [:] }
    private(set) var appendSeconds: [Double] = []
    /// The first error. The recording does not continue after it.
    private(set) var error: Error?

    init(directory: URL) throws {
        writer = try FrameStreamWriter(directory: directory)
    }

    func frame(_ sampleBuffer: CMSampleBuffer) {
        let arrival = hostSeconds()
        guard error == nil else { return }
        do {
            guard let buffer = sampleBuffer.imageBuffer else {
                return try writer.appendDrop(time: sampleBuffer.presentationTimeStamp, reason: "no image buffer")
            }
            try writer.append(
                buffer, time: sampleBuffer.presentationTimeStamp, hostSeconds: arrival, effects: effects())
            appendSeconds.append(hostSeconds() - arrival)
        } catch {
            self.error = error
        }
    }

    func drop(_ sampleBuffer: CMSampleBuffer) {
        guard error == nil else { return }
        let reason =
            CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            as? String ?? "unknown"
        do {
            try writer.appendDrop(time: sampleBuffer.presentationTimeStamp, reason: reason)
        } catch {
            self.error = error
        }
    }
}
