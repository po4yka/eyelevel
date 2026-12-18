@preconcurrency import AVFoundation
import Foundation

/// The capture queue submits immutable samples. Only the storage queue writes until finish drains it.
final class RecordingSink: @unchecked Sendable {
    private let storage: RecordingStorage
    // Reserve before copying. The minimum charge bounds closures and drop records too.
    static let minimumCharge = 1 << 20
    static let storageLimit = 32 * minimumCharge
    var peakReservation: Int { storage.peak }
    private var firstDisplayTime: CMTime?
    private(set) var preRollFrames = 0
    private(set) var preRollDrops = 0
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
        storage = RecordingStorage(label: "eyelevel.recording", limit: min(limit, Self.storageLimit), items: 32)
        try RecordingSpace.check(directory, required: RecordingSpace.reserve)
        self.directory = directory
        self.window = window
        writer = try FrameStreamWriter(directory: directory, sessionID: sessionID)
    }

    func drain() { storage.drain() }

    /// Read only after capture stops and the storage queue drains.
    var targetBoundary: (lastFrame: Double, cutoff: Double)? {
        writer.lastTime.map { ($0.seconds, window.deadline) }
    }

    func abort() {
        drain()
        writer.abort()
    }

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

    func submit(bytes: Int = 0, _ prepare: () throws -> @Sendable () throws -> Void) {
        storage.submit(to: self, bytes: max(bytes, Self.minimumCharge), prepare)
    }

    /// Set once before camera startup. Only the serial camera callback changes it after startup.
    func pairWithDisplay(at time: CMTime) { firstDisplayTime = time }

    private func inPairedInterval(_ time: CMTime, drop: Bool) -> Bool {
        guard let firstDisplayTime else { return true }
        guard time.isNumeric, time.seconds >= 0 else {
            store { throw RecorderError.file("Invalid camera time during display startup.") }
            return false
        }
        if time < firstDisplayTime {
            if drop { preRollDrops += 1 } else { preRollFrames += 1 }
            return false
        }
        // All later timestamps must pass the usual order and continuity checks, even if the clock goes back.
        self.firstDisplayTime = nil
        return true
    }

    func enqueue(_ buffer: CVPixelBuffer, time: CMTime, arrival: Double, effects: [String: Bool]) {
        guard inPairedInterval(time, drop: false) else { return }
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
                    let fraction = storage.fraction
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
        guard inPairedInterval(time, drop: true) else { return }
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

/// Each source has its own serial writer. Only failure state is shared with the camera.
final class RecordingStorage: @unchecked Sendable {
    private let queue: DispatchQueue
    private let limit: Int
    private let items: Int
    private let lock = NSLock()
    private var reserved = 0
    private var count = 0
    private var highWater = 0

    init(label: String, limit: Int, items: Int) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        self.limit = limit
        self.items = items
    }

    var peak: Int { lock.withLock { highWater } }
    var fraction: Double { lock.withLock { Double(reserved) / Double(limit) } }

    func drain() { queue.sync {} }

    private func reserve(_ bytes: Int) throws {
        try lock.withLock {
            guard bytes > 0, bytes <= limit - reserved, count < items else {
                throw RecorderError.incomplete(
                    "\(queue.label) queue full at \(reserved) reserved bytes and \(count) items. Capture stopped.")
            }
            reserved += bytes
            count += 1
            highWater = max(highWater, reserved)
        }
    }

    private func release(_ bytes: Int) {
        lock.withLock {
            reserved -= bytes
            count -= 1
        }
    }

    func submit(to sink: RecordingSink, bytes: Int, _ prepare: () throws -> @Sendable () throws -> Void) {
        sink.store {
            try reserve(bytes)
            do {
                let write = try prepare()
                queue.async { [self] in
                    defer { release(bytes) }
                    autoreleasepool { sink.store(write) }
                }
            } catch {
                release(bytes)
                throw error
            }
        }
    }
}
