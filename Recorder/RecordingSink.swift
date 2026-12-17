@preconcurrency import AVFoundation
import Foundation

/// The capture queue submits immutable samples. Only the storage queue writes until finish drains it.
final class RecordingSink: @unchecked Sendable {
    private let storage = DispatchQueue(label: "eyelevel.recording", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 2)
    private let directory: URL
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
        // The capture owner stops callbacks before it calls finish.
        storage.sync {}
        if let reason = failure ?? self.failure(status) {
            throw RecorderError.incomplete(reason)
        }
        guard writer.frames > 0 else { throw RecorderError.incomplete("The camera supplied no frames.") }
        try writer.close(targetsSHA256: targetsSHA256)
    }

    private let window: RecordingWindow

    init(directory: URL, window: RecordingWindow) throws {
        try RecordingSpace.check(directory, required: RecordingSpace.reserve)
        self.directory = directory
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
            lock.withLock { storageError = storageError ?? error }
        }
    }

    /// At most one active item and one pending item, including the copy in progress.
    func submit(_ prepare: () throws -> @Sendable () throws -> Void) {
        store {
            guard slots.wait(timeout: .now()) == .success else {
                throw RecorderError.incomplete("Recording queue full. Capture stopped before a frame could be stored.")
            }
            do {
                let write = try prepare()
                storage.async { [self] in
                    defer { slots.signal() }
                    autoreleasepool { store(write) }
                }
            } catch {
                slots.signal()
                throw error
            }
        }
    }

    func enqueue(_ buffer: CVPixelBuffer, time: CMTime, arrival: Double, effects: [String: Bool]) {
        submit {
            let input = try RecordingFrame(buffer, time: time, arrival: arrival, effects: effects)
            return { [self] in
                if writer.frames > 0 && writer.frames.isMultiple(of: 30) {
                    try RecordingSpace.check(directory, required: RecordingSpace.reserve)
                }
                try writer.append(input)
                if writer.frames == 30 || writer.frames.isMultiple(of: 1800) {
                    try writer.checkpoint(in: directory)
                }
                let duration = hostSeconds() - arrival
                if appendSeconds.count < 3600 {
                    appendSeconds.append(duration)
                } else {
                    appendSeconds[(writer.frames - 1) % 3600] = duration
                }
            }
        }
    }

    private func frame(_ sampleBuffer: CMSampleBuffer) {
        let arrival = hostSeconds()
        guard window.contains(arrival) else { return }
        let time = sampleBuffer.presentationTimeStamp
        guard let buffer = sampleBuffer.imageBuffer else {
            return enqueueDrop(time: time, reason: "no image buffer")
        }
        enqueue(buffer, time: time, arrival: arrival, effects: capture?.effects ?? [:])
    }

    func enqueueDrop(time: CMTime, reason: String) {
        submit { { [self] in try writer.appendDrop(time: time, reason: reason) } }
    }

    private func drop(_ sampleBuffer: CMSampleBuffer) {
        guard window.contains(hostSeconds()) else { return }
        let reason =
            CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            as? String ?? "unknown"
        enqueueDrop(time: sampleBuffer.presentationTimeStamp, reason: reason)
    }
}
