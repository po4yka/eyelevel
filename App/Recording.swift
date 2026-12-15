@preconcurrency import AVFoundation
import Foundation

/// The launch modes of the recorder: `--record <directory> <seconds> [--targets <count>]` and `--verify <stream directory>`.
/// A recording has the face of the user. It runs only on this explicit command, and the directory must be one that Git ignores (DATA_AND_TRAINING.md section 1).
enum Recording {
    static func record(arguments: [String]) -> Never {
        let all = CommandLine.arguments
        let count = all.firstIndex(of: "--targets").map { all.dropFirst($0 + 1).first ?? "" }
        guard arguments.count >= 2, let limits = RecordingLimits(seconds: arguments[1], targets: count) else {
            print(
                "usage: --record <directory> <seconds up to 86400> [--targets <count up to \(RecordingLimits.maxTargets)>]"
            )
            exit(2)
        }
        let directory: URL
        do {
            directory = try RecordingLimits.directory(arguments[0])
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
        let granted = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                let camera = CameraCapture.cameras().first
            else { throw CaptureError.cameraNotFound }
            let name = Date().formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
            let session = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let run = try RecordingRun(camera: camera, session: session, seconds: limits.seconds)
            if let targets = limits.targets { FixationRecording.run(run, session: session, targets: targets) }
            Thread.sleep(forTimeInterval: max(0, run.window.deadline - hostSeconds()))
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
    static func end(_ run: RecordingRun, failure: String? = nil) -> Never {
        do {
            print(try run.stop())
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        if let failure {
            print("FAIL: \(failure)")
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
            let report = try FrameStreamReader(directory: stream).verify()
            let faults = targetFaults(stream)
            for fault in faults { print("stream fault: \(fault)") }
            print("bit-exact test: \(report.frames) frames, \(report.failed) with a difference \(report.examples)")
            let passed = report.failed == 0 && faults.isEmpty && report.frames > 0
            print(passed ? "PASS" : "FAIL")
            exit(passed ? 0 : 1)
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
    let window: RecordingWindow

    var usesHostClock: Bool { capture.usesHostClock }

    init(camera: CameraChoice, session: URL, seconds: Double) throws {
        self.camera = camera
        stream = session.appendingPathComponent(
            String(camera.name.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : "-" }))
        window = RecordingWindow(start: hostSeconds(), seconds: seconds)
        let sink = try RecordingSink(directory: stream, window: window)
        let capture = sink.makeCapture()
        try capture.start(cameraID: camera.id)
        (self.sink, self.capture) = (sink, capture)
    }

    /// Stops the capture, closes the stream, and gives the report.
    func stop() throws -> String {
        // `stop` returns after the last callback, so the sink has no other user from here.
        capture.stop()
        let elapsed = hostSeconds() - window.start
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
