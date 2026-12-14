@preconcurrency import AVFoundation

struct CameraChoice: Identifiable, Hashable {
    let id: String
    let name: String
}

/// Captures frames from one physical camera and gives each sample buffer to `onFrame` on the capture queue.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "eyelevel.capture", qos: .userInteractive)
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    private let onDrop: (@Sendable (CMSampleBuffer) -> Void)?
    private var device: AVCaptureDevice?

    /// `onDrop` gets each frame that the session did not give to `onFrame`, on the capture queue.
    init(
        onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onDrop: (@Sendable (CMSampleBuffer) -> Void)? = nil
    ) {
        self.onFrame = onFrame
        self.onDrop = onDrop
    }

    /// The physical cameras. The virtual camera of this project is not a capture input.
    static func cameras() -> [CameraChoice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
            position: .unspecified
        )
        .devices
        .filter { $0.uniqueID != VirtualCamera.deviceID.uuidString }
        // The built-in camera is first, so that it is the default selection.
        .sorted { $0.deviceType == .builtInWideAngleCamera && $1.deviceType != .builtInWideAngleCamera }
        .map { CameraChoice(id: $0.uniqueID, name: $0.localizedName) }
    }

    func start(cameraID: String) throws {
        guard cameraID != VirtualCamera.deviceID.uuidString, let device = AVCaptureDevice(uniqueID: cameraID) else {
            throw CaptureError.cameraNotFound
        }
        let input = try AVCaptureDeviceInput(device: device)
        self.device = device
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat,
            kCVPixelBufferWidthKey as String: VirtualCamera.width,
            kCVPixelBufferHeightKey as String: VirtualCamera.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        output.setSampleBufferDelegate(self, queue: queue)

        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CaptureError.cannotConfigure
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    /// The capture timestamps are on the host clock. A measurement compares them with host times.
    var usesHostClock: Bool { session.synchronizationClock == CMClockGetHostTimeClock() }

    /// The state of the macOS video effects on the camera that captures.
    var effects: [String: Bool] {
        guard let device else { return [:] }
        return [
            "centerStage": device.isCenterStageActive, "portrait": device.isPortraitEffectActive,
            "studioLight": device.isStudioLightActive, "backgroundReplacement": device.isBackgroundReplacementActive,
            "reactionInProgress": !device.reactionEffectsInProgress.isEmpty,
        ]
    }

    /// Returns after the last frame callback.
    func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        session.stopRunning()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        // No output can add a callback now, so this waits for the last one.
        queue.sync {}
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        onFrame(sampleBuffer)
    }

    func captureOutput(_: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        onDrop?(sampleBuffer)
    }
}

enum CaptureError: LocalizedError {
    case cameraNotFound
    case cannotConfigure

    var errorDescription: String? {
        switch self {
        case .cameraNotFound: "The camera is not available."
        case .cannotConfigure: "The capture session does not accept the 1280 x 720 configuration."
        }
    }
}
