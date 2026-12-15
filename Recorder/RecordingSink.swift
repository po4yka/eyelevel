@preconcurrency import AVFoundation
import Foundation

/// Stores each frame on the capture queue. Only that queue uses it until the capture stops.
final class RecordingSink: @unchecked Sendable {
    let writer: FrameStreamWriter
    private weak var capture: CameraCapture?
    private(set) var appendSeconds: [Double] = []
    /// The first error. The recording does not continue after it.
    private let lock = NSLock()
    private var storageError: Error?
    var error: Error? { lock.withLock { storageError } }

    func failure(_ status: CaptureMonitor.Status) -> String? {
        if let error { return error.localizedDescription }
        switch status {
        case .failed(let message): return message
        case .interrupted: return "Camera capture was interrupted."
        case .waiting, .running: return nil
        }
    }

    func finish(status: CaptureMonitor.Status, failure: String?, targetsSHA256: String) throws {
        if let reason = failure ?? self.failure(status) {
            throw RecorderError.incomplete(reason)
        }
        try writer.close(targetsSHA256: targetsSHA256)
    }

    private let window: RecordingWindow

    init(directory: URL, window: RecordingWindow) throws {
        self.window = window
        writer = try FrameStreamWriter(directory: directory)
    }

    func makeCapture() -> CameraCapture {
        let camera = CameraCapture(onFrame: { self.frame($0) }, onDrop: { self.drop($0) })
        capture = camera
        return camera
    }

    func store(_ write: () throws -> Void) {
        guard error == nil else { return }
        do {
            try write()
        } catch {
            lock.withLock { storageError = error }
        }
    }

    private func frame(_ sampleBuffer: CMSampleBuffer) {
        let arrival = hostSeconds()
        guard window.contains(arrival) else { return }
        store {
            guard let buffer = sampleBuffer.imageBuffer else {
                return try writer.appendDrop(time: sampleBuffer.presentationTimeStamp, reason: "no image buffer")
            }
            try writer.append(
                buffer, time: sampleBuffer.presentationTimeStamp, hostSeconds: arrival, effects: capture?.effects ?? [:]
            )
            appendSeconds.append(hostSeconds() - arrival)
        }
    }

    private func drop(_ sampleBuffer: CMSampleBuffer) {
        guard window.contains(hostSeconds()) else { return }
        let reason =
            CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            as? String ?? "unknown"
        store {
            try writer.appendDrop(time: sampleBuffer.presentationTimeStamp, reason: reason)
        }
    }
}
