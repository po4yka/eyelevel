import AVFoundation
@preconcurrency import CoreMediaIO
@preconcurrency import CoreMediaIO.CMIOSampleBuffer
import Foundation
import os

/// The system owns the callback. Look up its signal by stream ID so a late callback cannot access a released object.
final class BuiltInStream: @unchecked Sendable {
    private static let signals = OSAllocatedUnfairLock(uncheckedState: [CMIOStreamID: QueueTiming]())
    private let timing: QueueTiming
    private var readings = QueueReadings()
    var queueReport: String {
        readings.report + "\nCMIO capacity \(CMSimpleQueueGetCapacity(buffers)), unused notifications \(timing.unused)"
    }
    private let device: CMIODeviceID
    private let stream: CMIOStreamID
    private let buffers: CMSimpleQueue
    private(set) var continuity = InputContinuity()
    private let queue: DispatchQueue
    typealias Receiver = @Sendable (CMSampleBuffer, Bool) -> Void
    private let receive: Receiver

    static func supports(builtIn: Bool, pixelFormat: OSType, needsDropCallbacks: Bool, effects: Bool) -> Bool {
        builtIn && pixelFormat == VirtualCamera.pixelFormat && !needsDropCallbacks && !effects
    }

    static var needsSystemEffects: Bool {
        AVCaptureDevice.isPortraitEffectEnabled || AVCaptureDevice.isStudioLightEnabled
            || AVCaptureDevice.isBackgroundReplacementEnabled || AVCaptureDevice.isCenterStageEnabled
            || AVCaptureDevice.reactionEffectGesturesEnabled
    }

    init(uid: String, queue: DispatchQueue, receive: @escaping Receiver) throws {
        guard let device = CameraHardware.device(uid: uid),
            let stream = CameraHardware.stream(of: device, input: true)
        else { throw CaptureError.cameraNotFound }
        self.device = device
        self.stream = stream
        self.queue = queue
        self.receive = receive
        let signal = QueueTiming(queue: queue)
        timing = signal
        guard
            Self.signals.withLockUnchecked({ signals in
                guard signals[stream] == nil else { return false }
                signals[stream] = signal
                return true
            })
        else { throw CaptureError.session("The input stream already has a reader.") }
        var copied: Unmanaged<CMSimpleQueue>?
        let status = CMIOStreamCopyBufferQueue(
            stream,
            { id, token, _ in
                let now = hostSeconds()
                BuiltInStream.signals.withLockUnchecked { $0[id] }?.notify(token, at: now)
            }, nil, &copied)
        guard status == noErr, let copied else {
            Self.remove(stream)
            throw CaptureError.session("Cannot get the camera queue (\(status)).")
        }
        buffers = copied.takeRetainedValue()
        signal.signal.setEventHandler { [weak self] in self?.drain() }
        let result = CMIODeviceStartStream(device, stream)
        guard result == noErr else {
            Self.remove(stream)
            throw CaptureError.session("Cannot start camera input (\(result)).")
        }
    }

    private static func remove(_ stream: CMIOStreamID) {
        CMIOStreamCopyBufferQueue(stream, nil, nil, nil)
        signals.withLockUnchecked { $0.removeValue(forKey: stream) }?.signal.cancel()
    }

    func stop() -> OSStatus {
        let status = CMIODeviceStopStream(device, stream)
        Self.remove(stream)
        queue.sync { drain() }
        return status
    }

    private func drain() {
        while true {
            let depth = CMSimpleQueueGetCount(buffers)
            guard let item = CMSimpleQueueDequeue(buffers) else { return }
            let removed = hostSeconds()
            let notified = timing.take(item)
            let sample = Unmanaged<CMSampleBuffer>.fromOpaque(item).takeRetainedValue()
            readings.observe(
                depth: Int(depth), pts: sample.presentationTimeStamp.seconds, notified: notified, removed: removed)
            continuity.observe(CMIOSampleBufferGetSequenceNumber(sample))
            autoreleasepool { receive(sample, depth > 1) }
        }
    }

    static func hostTimeMatches(_ sample: CMSampleBuffer) -> Bool {
        guard let key = kCMIOSampleBufferAttachmentKey_HostTime?.takeUnretainedValue(),
            let host = CMGetAttachment(sample, key: key, attachmentModeOut: nil) as? NSNumber
        else { return false }
        return matches(sample.presentationTimeStamp, nanoseconds: host.doubleValue)
    }

    static func matches(_ pts: CMTime, nanoseconds: Double) -> Bool {
        guard pts.isNumeric, pts.epoch == 0, pts.timescale > 0, nanoseconds > 0 else { return false }
        // The stream can round the presentation time to its own time scale.
        return abs(pts.seconds - nanoseconds / 1e9) <= min(1 / Double(pts.timescale), 0.00001)
    }
}

/// Only gaps between two valid sequence numbers can establish a loss count.
struct InputContinuity {
    private var previous: UInt64?
    private(set) var missing: UInt64? = 0

    mutating func observe(_ number: UInt64) {
        guard number != .max, let missing else {
            self.missing = nil
            return
        }
        defer { previous = number }
        guard let previous else { return }
        guard number > previous else {
            self.missing = nil
            return
        }
        self.missing = missing + (number - previous - 1)
    }
}
