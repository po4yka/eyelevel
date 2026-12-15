import CoreVideo
import Foundation

/// One monitor per start. A callback that outlives its session can only reach the old monitor.
final class CaptureMonitor: @unchecked Sendable {
    enum Status: Equatable {
        case waiting, running, interrupted
        case failed(String)
    }

    private let lock = NSLock()
    private var active = true
    private var revision = 0
    private var interrupted = false
    private var failure: String?
    private var firstWait: Double?
    private var lastFrame: Double?
    private var currentEffects: [String: Bool] = [:]
    private let handler: (@Sendable ([String: Bool]) -> Void)?

    init(handler: (@Sendable ([String: Bool]) -> Void)? = nil) {
        self.handler = handler
    }

    var failureReason: String? { lock.withLock { failure } }

    var effects: [String: Bool] { lock.withLock { currentEffects } }

    /// Read the camera outside the lock. Discard a read if a newer observation began while it ran.
    func refresh(_ read: () -> [String: Bool]) {
        let version = lock.withLock {
            revision += 1
            return revision
        }
        let values = read()
        lock.withLock {
            guard active, version == revision else { return }
            currentEffects = values
            handler?(values)
        }
    }

    /// Freeze the effects while capture callbacks drain and the owner invalidates the epoch.
    func stop(drain: () -> Void = {}) {
        lock.withLock { active = false }
        drain()
        lock.withLock {
            currentEffects = [:]
            handler?([:])
        }
    }

    func frame(at time: Double) {
        lock.withLock { lastFrame = time }
    }

    func interrupt(_ value: Bool) {
        lock.withLock {
            interrupted = value
            firstWait = nil
            lastFrame = nil
        }
    }

    func fail(_ reason: String) {
        lock.withLock { failure = reason }
    }

    /// Uptime excludes system sleep. Give the camera time to deliver its first frame after an interruption.
    func status(running: Bool, now: Double) -> Status {
        lock.withLock {
            if let failure { return .failed(failure) }
            if interrupted { return .interrupted }
            guard active, running else { return .failed("The camera session stopped.") }
            let start = firstWait ?? now
            firstWait = start
            guard now - (lastFrame ?? start) < 10 else {
                return .failed("The camera did not supply a frame for 10 seconds.")
            }
            return lastFrame == nil ? .waiting : .running
        }
    }
}

/// Never log arbitrary camera metadata or the contents of a vendor-specific color value.
enum CaptureColor {
    static func description(of buffer: CVPixelBuffer) -> String {
        func name(_ key: CFString, known: [CFString]) -> String {
            guard let value = CVBufferCopyAttachment(buffer, key, nil) as? String else { return "absent" }
            return known.contains { $0 as String == value } ? value : "other"
        }
        let matrix = name(
            kCVImageBufferYCbCrMatrixKey,
            known: [kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4])
        let transfer = name(
            kCVImageBufferTransferFunctionKey,
            known: [kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB])
        let primaries = name(kCVImageBufferColorPrimariesKey, known: [kCVImageBufferColorPrimaries_ITU_R_709_2])
        return
            "format \(CVPixelBufferGetPixelFormatType(buffer)), matrix \(matrix), transfer \(transfer), primaries \(primaries)"
    }
}
