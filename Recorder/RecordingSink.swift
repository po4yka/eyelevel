@preconcurrency import AVFoundation
import Foundation

/// The capture queue submits immutable samples. Only the storage queue writes until finish drains it.
final class RecordingSink: @unchecked Sendable {
    private let storage = DispatchQueue(label: "eyelevel.recording", qos: .userInitiated)
    // Reserve before copying. The minimum charge bounds closures and drop records too.
    static let minimumCharge = 1 << 20
    static let storageLimit = 32 * minimumCharge
    private var reserved = 0
    private(set) var peakReservation = 0
    private let limit: Int
    private let directory: URL
    let writer: FrameStreamWriter
    let monitor: LiveRecordingQuality?
    private weak var capture: CameraCapture?
    private(set) var appendSeconds: [Double] = []
    /// The arrival of the first and the last stored frame. The rates of the report use this span, not the time to start and stop the camera.
    private(set) var arrivals: (first: Double, last: Double)?
    /// The first error. The recording does not continue after it.
    private let lock = NSLock()
    private var lastPresentation: Double?
    var latestFrameTime: Double? { lock.withLock { lastPresentation } }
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

    @discardableResult func finish(
        status: CaptureMonitor.Status, failure: String?, targetsSHA256: String, context: RecordingContext? = nil
    ) throws -> StreamEnd {
        // The capture owner stops callbacks before it calls finish.
        drain()
        if let reason = failure ?? self.failure(status) {
            throw RecorderError.incomplete(reason)
        }
        guard writer.frames > 0 else { throw RecorderError.incomplete("The camera supplied no frames.") }
        return try writer.close(targetsSHA256: targetsSHA256, context: context)
    }

    private let window: RecordingWindow

    init(
        directory: URL, window: RecordingWindow, sessionID: UUID = UUID(), limit: Int = RecordingSink.storageLimit,
        monitor: LiveRecordingQuality? = nil
    )
        throws
    {
        self.monitor = monitor
        self.limit = min(limit, Self.storageLimit)
        try RecordingSpace.check(directory, required: RecordingSpace.reserve)
        self.directory = directory
        self.window = window
        writer = try FrameStreamWriter(directory: directory, sessionID: sessionID)
    }

    func drain() { storage.sync {} }

    func makeCapture() -> CameraCapture {
        let camera = CameraCapture(onFrame: { sample, _ in self.frame(sample) }, onDrop: { self.drop($0) })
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

    private func reserve(_ charge: Int) throws {
        try lock.withLock {
            guard charge <= limit - reserved else {
                throw RecorderError.incomplete("Recording queue full at \(reserved) reserved bytes. Capture stopped.")
            }
            reserved += charge
            peakReservation = max(peakReservation, reserved)
        }
    }

    func submit(bytes: Int = 0, _ prepare: () throws -> @Sendable () throws -> Void) {
        store {
            let charge = max(bytes, Self.minimumCharge)
            try reserve(charge)
            do {
                let write = try prepare()
                storage.async { [self] in
                    defer { lock.withLock { reserved -= charge } }
                    autoreleasepool { store(write) }
                }
            } catch {
                lock.withLock { reserved -= charge }
                throw error
            }
        }
    }

    func enqueue(_ buffer: CVPixelBuffer, time: CMTime, arrival: Double, effects: [String: Bool]) {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard (1...8192).contains(width), (1...8192).contains(height),
            let sample = try? PlaneRows.sampleBytes(CVPixelBufferGetPixelFormatType(buffer))
        else {
            store { throw RecorderError.file("unsupported capture layout") }
            return
        }
        let size = (width * height + 2 * ((width + 1) / 2) * ((height + 1) / 2)) * sample
        submit(bytes: size) {
            let input = try RecordingFrame(buffer, time: time, arrival: arrival, effects: effects)
            guard input.rows.reduce(0, { $0 + $1.bytes.count }) == size else {
                throw RecorderError.incomplete("The planes do not match the capture dimensions.")
            }
            return { [self] in
                var free: Int64?
                if writer.frames.isMultiple(of: 30) && (writer.frames > 0 || monitor != nil) {
                    let bytes = try RecordingSpace.available(directory)
                    try RecordingSpace.validate(available: bytes, required: RecordingSpace.reserve)
                    free = bytes
                }
                let frame = try writer.append(input)
                lock.withLock { lastPresentation = time.seconds }
                if writer.frames == 30 || writer.frames.isMultiple(of: 1800) {
                    try writer.checkpoint(in: directory)
                }
                if let monitor {
                    let fraction = lock.withLock { Double(reserved) / Double(limit) }
                    monitor.store(frame, directory: directory, quality: writer.quality, queue: fraction, free: free)
                }
                arrivals = (arrivals?.first ?? arrival, arrival)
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
        submit {
            { [self] in
                try writer.appendDrop(time: time, reason: reason)
                monitor?.drop()
            }
        }
    }

    private func drop(_ sampleBuffer: CMSampleBuffer) {
        guard window.contains(hostSeconds()) else { return }
        let reason =
            CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            as? String ?? "unknown"
        enqueueDrop(time: sampleBuffer.presentationTimeStamp, reason: reason)
    }
}
