@preconcurrency import AVFoundation
import os

/// Captures from one camera in one capture format and gives each frame to `onFrame` on a queue of this object. For the measurements of the capture formats.
final class FormatCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "eyelevel.format-capture")
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    private let drops = OSAllocatedUnfairLock(initialState: 0)

    /// True when the camera holds the frame rate of the source profile in this format.
    let holdsFrameRate: Bool

    /// Nil when the session cannot use the camera.
    init?(
        _ format: AVCaptureDevice.Format, of device: AVCaptureDevice,
        onFrame: @escaping @Sendable (CMSampleBuffer) -> Void
    ) {
        self.onFrame = onFrame
        // A camera of a different device is not ready for some time after the session before this one stops.
        let limit = hostSeconds() + 10
        while !device.isConnected || device.isSuspended || device.isInUseByAnotherApplication, hostSeconds() < limit {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // No size key: the output gives the frame size of the format.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input),
            session.canAddOutput(output), (try? device.lockForConfiguration()) != nil
        else { return nil }
        session.addInput(input)
        session.addOutput(output)
        // The lock stays until the session runs, so that the session preset does not replace the format.
        device.activeFormat = format
        session.startRunning()
        device.unlockForConfiguration()
        holdsFrameRate = CameraCapture.holdFrameRate(of: device)
        super.init()
        output.setSampleBufferDelegate(self, queue: queue)
    }

    /// The frames that the session did not give to `onFrame`.
    var dropped: Int { drops.withLock { $0 } }

    var usesHostClock: Bool { session.synchronizationClock == CMClockGetHostTimeClock() }

    /// Returns after the last frame callback.
    func stop() {
        session.stopRunning()
        queue.sync {}
    }

    func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        onFrame(sample)
    }

    func captureOutput(_: AVCaptureOutput, didDrop _: CMSampleBuffer, from _: AVCaptureConnection) {
        drops.withLock { $0 += 1 }
    }

    /// One format for each frame size: the first that supports the frame rate of the source profile.
    static func formats(of device: AVCaptureDevice) -> [AVCaptureDevice.Format] {
        let rate = 1 / VirtualCamera.frameDuration.seconds
        var sizes = Set<String>()
        return device.formats.filter { format in
            // The tolerance is for a format that gives its maximum as 29.97.
            format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= rate && $0.maxFrameRate >= rate - 0.1 }
                && sizes.insert(name(format.formatDescription.dimensions)).inserted
        }
    }

    static func name(_ size: CMVideoDimensions) -> String { "\(size.width)x\(size.height)" }
}
