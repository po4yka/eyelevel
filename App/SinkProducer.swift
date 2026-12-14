import CoreMediaIO
import Foundation
import os

/// Sends sample buffers from the host to the sink stream of the virtual camera.
final class SinkProducer: @unchecked Sendable {
    private var deviceID = CMIODeviceID(kCMIOObjectUnknown)
    private var streamID = CMIOStreamID(kCMIOObjectUnknown)
    /// The capture queue enqueues while the main thread starts and stops.
    private let queue = OSAllocatedUnfairLock<CMSimpleQueue?>(uncheckedState: nil)

    func start() throws {
        guard queue.withLockUnchecked({ $0 == nil }) else { return }
        guard
            let device = Self.objects(of: CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices)
                .first(where: { Self.string(of: $0, kCMIODevicePropertyDeviceUID) == VirtualCamera.deviceID.uuidString }
                )
        else {
            throw SinkError.deviceNotFound
        }
        // Direction 0 is an output stream: the host writes to it.
        guard
            let stream = Self.objects(of: device, kCMIODevicePropertyStreams)
                .first(where: { Self.number(of: $0, kCMIOStreamPropertyDirection) == 0 })
        else {
            throw SinkError.sinkNotFound
        }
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
        return queue.withLockUnchecked { queue in
            guard let queue, CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return false }
            let element = Unmanaged.passRetained(sampleBuffer)
            guard CMSimpleQueueEnqueue(queue, element: element.toOpaque()) == noErr else {
                element.release()
                return false
            }
            return true
        }
    }

    // MARK: CMIO properties

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func objects(of object: CMIOObjectID, _ selector: Int) -> [CMIOObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &result) == noErr else { return [] }
        return Array(result.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func number(of object: CMIOObjectID, _ selector: Int) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard
            CMIOObjectGetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
                == noErr
        else { return nil }
        return value
    }

    private static func string(of object: CMIOObjectID, _ selector: Int) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let status = withUnsafeMutablePointer(to: &value) {
            CMIOObjectGetPropertyData(
                object, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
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
