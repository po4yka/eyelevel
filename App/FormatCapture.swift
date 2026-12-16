@preconcurrency import AVFoundation

/// Captures from one camera in one capture format and gives each frame to `onFrame` on a queue of this object. For the measurements of the capture formats.
final class FormatCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "eyelevel.format-capture")
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    private let onDrop: @Sendable (Double) -> Void

    /// The device accepted both frame durations. Delivery cadence is a separate measurement.
    let rateConfigured: Bool

    init(
        _ format: AVCaptureDevice.Format, of device: AVCaptureDevice,
        onDrop: @escaping @Sendable (Double) -> Void = { _ in },
        onFrame: @escaping @Sendable (CMSampleBuffer) -> Void
    ) throws {
        self.onFrame = onFrame
        self.onDrop = onDrop
        // A camera of a different device is not ready for some time after the session before this one stops.
        try CameraReadiness.wait(until: hostSeconds() + 10) {
            CameraReadiness.problem(
                connected: device.isConnected, suspended: device.isSuspended, busy: device.isInUseByAnotherApplication)
        }
        output.alwaysDiscardsLateVideoFrames = true
        // No size key: the output gives the frame size of the format.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        let input = try AVCaptureDeviceInput(device: device)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            try session.attach(input, output: output)
            // Keep the lock until the session runs so the preset cannot replace the format.
            device.activeFormat = format
            let configured = CameraCapture.setRate(device)
            session.startRunning()
            rateConfigured = configured && CameraCapture.rateMatches(device)
            guard device.activeFormat == format else {
                session.stopRunning()
                throw CaptureError.session("The camera changed the requested survey format.")
            }
        }
        guard session.isRunning else { throw CaptureError.session("The camera session did not start.") }
        super.init()
        output.setSampleBufferDelegate(self, queue: queue)
    }

    var usesHostClock: Bool { session.synchronizationClock == CMClockGetHostTimeClock() }

    /// Returns after the last frame callback.
    func stop() {
        session.stopRunning()
        CameraClient.drain(output, queue: queue)
    }

    func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        onFrame(sample)
    }

    func captureOutput(_: AVCaptureOutput, didDrop _: CMSampleBuffer, from _: AVCaptureConnection) {
        onDrop(hostSeconds())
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
