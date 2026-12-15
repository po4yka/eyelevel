@preconcurrency import AVFoundation
import Foundation

/// Stores each frame on the capture queue. Only that queue uses it until the capture stops.
final class RecordingSink: @unchecked Sendable {
    let writer: FrameStreamWriter
    private weak var capture: CameraCapture?
    private(set) var appendSeconds: [Double] = []
    /// The first error. The recording does not continue after it.
    private(set) var error: Error?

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

    private func frame(_ sampleBuffer: CMSampleBuffer) {
        let arrival = hostSeconds()
        guard error == nil, window.contains(arrival) else { return }
        do {
            guard let buffer = sampleBuffer.imageBuffer else {
                return try writer.appendDrop(time: sampleBuffer.presentationTimeStamp, reason: "no image buffer")
            }
            try writer.append(
                buffer, time: sampleBuffer.presentationTimeStamp, hostSeconds: arrival, effects: capture?.effects ?? [:]
            )
            appendSeconds.append(hostSeconds() - arrival)
        } catch {
            self.error = error
        }
    }

    private func drop(_ sampleBuffer: CMSampleBuffer) {
        guard error == nil, window.contains(hostSeconds()) else { return }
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
