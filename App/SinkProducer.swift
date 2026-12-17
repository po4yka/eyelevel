import CoreMediaIO
import Foundation
import os

/// Sends sample buffers from the host to the sink stream of the virtual camera.
final class SinkProducer: FrameSink, @unchecked Sendable {
    private var deviceID = CMIODeviceID(kCMIOObjectUnknown)
    private var streamID = CMIOStreamID(kCMIOObjectUnknown)
    /// The capture queue enqueues while the main thread starts and stops.
    private let queue = OSAllocatedUnfairLock<CMSimpleQueue?>(uncheckedState: nil)
    private let stall = OSAllocatedUnfairLock(initialState: SinkStall())

    /// True when the extension stopped reading: it crashed, or the system replaced it.
    var stalled: Bool { stall.withLock { $0.stalled } }

    func start() throws {
        guard queue.withLockUnchecked({ $0 == nil }) else { return }
        guard let device = CameraHardware.device(uid: VirtualCamera.deviceID.uuidString) else {
            throw SinkError.deviceNotFound
        }
        guard let stream = CameraHardware.stream(of: device, input: false) else { throw SinkError.sinkNotFound }
        var unmanagedQueue: Unmanaged<CMSimpleQueue>?
        let queueStatus = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &unmanagedQueue)
        guard queueStatus == noErr, let unmanagedQueue else {
            throw SinkError.status("CMIOStreamCopyBufferQueue", queueStatus)
        }
        let startStatus = CMIODeviceStartStream(device, stream)
        guard startStatus == noErr else {
            unmanagedQueue.release()
            throw SinkError.status("CMIODeviceStartStream", startStatus)
        }
        deviceID = device
        streamID = stream
        let started = unmanagedQueue.takeRetainedValue()
        stall.withLock { $0 = SinkStall() }
        queue.withLockUnchecked { $0 = started }
    }

    func stop() {
        guard
            let stopped = queue.withLockUnchecked({ queue -> CMSimpleQueue? in
                defer { queue = nil }
                return queue
            })
        else { return }
        CMIODeviceStopStream(deviceID, streamID)
        // Each element holds one retain from `enqueue`. Release the frames that the extension did not read.
        while let element = CMSimpleQueueDequeue(stopped) {
            Unmanaged<CMSampleBuffer>.fromOpaque(element).release()
        }
    }

    /// Returns false when the sink is full or stopped. The caller counts the frame as dropped.
    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool {
        nonisolated(unsafe) let sampleBuffer = sampleBuffer
        let accepted = queue.withLockUnchecked { queue in
            guard let queue, CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return false }
            let element = Unmanaged.passRetained(sampleBuffer)
            guard CMSimpleQueueEnqueue(queue, element: element.toOpaque()) == noErr else {
                element.release()
                return false
            }
            return true
        }
        stall.withLock { $0.observe(accepted: accepted) }
        return accepted
    }

}

enum SinkError: LocalizedError {
    case deviceNotFound
    case sinkNotFound
    case status(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .deviceNotFound: "The virtual camera is not installed. Activate the extension first."
        case .sinkNotFound: "The virtual camera has no sink stream."
        case .status(let call, let status): "\(call) failed with status \(status)."
        }
    }
}
