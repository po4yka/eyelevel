@preconcurrency import AVFoundation
import Foundation

/// The launch modes of the recorder: `--record <directory> <seconds>` and `--verify <stream directory>`.
/// A recording has the face of the user. It runs only on this explicit command, and the directory must be one that Git ignores (DATA_AND_TRAINING.md section 1).
enum Recording {
    static func record(arguments: [String]) -> Never {
        guard arguments.count >= 2, let seconds = Double(arguments[1]), seconds > 0 else {
            print("usage: --record <directory> <seconds>")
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
            let stream = URL(fileURLWithPath: arguments[0], isDirectory: true)
                .appendingPathComponent(name).appendingPathComponent(
                    String(camera.name.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : "-" }))
            print(try record(camera, to: stream, seconds: seconds))
            finish(stream)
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

    /// Runs the bit-exact test on a stream and ends the process.
    private static func finish(_ stream: URL) -> Never {
        do {
            let reader = try FrameStreamReader(directory: stream)
            let failed = reader.framesThatFailVerification()
            let faults = reader.structureFaults()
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

    private static func record(_ camera: CameraChoice, to stream: URL, seconds: Double) throws -> String {
        let sink = try RecordingSink(directory: stream)
        let capture = CameraCapture(onFrame: { sink.frame($0) }, onDrop: { sink.drop($0) })
        sink.effects = { capture.effects }
        try capture.start(cameraID: camera.id)
        let start = hostSeconds()
        Thread.sleep(forTimeInterval: seconds)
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
