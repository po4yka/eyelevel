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
    private var observations: [NSKeyValueObservation] = []

    /// Gets the state of the video effects after the start and at each change, on a thread of the system. Set it before `start`.
    var onEffects: (@Sendable ([String: Bool]) -> Void)?

    /// `onDrop` gets each frame that the session did not give to `onFrame`, on the capture queue.
    init(
        onFrame: @escaping @Sendable (CMSampleBuffer) -> Void, onDrop: (@Sendable (CMSampleBuffer) -> Void)? = nil
    ) {
        self.onFrame = onFrame
        self.onDrop = onDrop
    }

    /// Asks for the camera permission and waits for the answer. For a mode without a window.
    static func waitForAccess() -> Bool {
        let granted = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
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
        _ = Self.holdFrameRate(of: device)
        self.device = device
        // Before the session runs, so that the first frame sees the state. The handlers use no mutable state of this object: an observation can call one while `stop` runs.
        let handler = onEffects
        // The headers of the SDK give these properties as key-value observable. They do not say that for Studio Light, and Edge Light is a class property that this code does not observe.
        observations = [
            Self.watch(\.isCenterStageActive, on: device, handler),
            Self.watch(\.isPortraitEffectActive, on: device, handler),
            Self.watch(\.isStudioLightActive, on: device, handler),
            Self.watch(\.isBackgroundReplacementActive, on: device, handler),
            Self.watch(\.reactionEffectsInProgress, on: device, handler),
        ]
        handler?(Self.effects(of: device))
        session.startRunning()
    }

    /// Without this, the camera can decrease its frame rate for a longer exposure in low light. Returns false when the active format does not support the frame duration of the source profile.
    static func holdFrameRate(of device: AVCaptureDevice) -> Bool {
        let duration = VirtualCamera.frameDuration
        // A duration outside the ranges of the format raises an exception.
        guard
            device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameDuration <= duration && duration <= $0.maxFrameDuration
            }), (try? device.lockForConfiguration()) != nil
        else { return false }
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
        return true
    }

    private static func watch<Value>(
        _ keyPath: KeyPath<AVCaptureDevice, Value>, on device: AVCaptureDevice,
        _ handler: (@Sendable ([String: Bool]) -> Void)?
    ) -> NSKeyValueObservation {
        device.observe(keyPath) { device, _ in handler?(effects(of: device)) }
    }

    /// The capture timestamps are on the host clock. A measurement compares them with host times.
    var usesHostClock: Bool { session.synchronizationClock == CMClockGetHostTimeClock() }

    /// The state of the macOS video effects on the camera that captures.
    var effects: [String: Bool] { device.map(Self.effects) ?? [:] }

    private static func effects(of device: AVCaptureDevice) -> [String: Bool] {
        [
            "centerStage": device.isCenterStageActive, "portrait": device.isPortraitEffectActive,
            "studioLight": device.isStudioLightActive, "backgroundReplacement": device.isBackgroundReplacementActive,
            "reactionInProgress": !device.reactionEffectsInProgress.isEmpty,
            // Edge Light is a light on the screen, not a change of the video by the system.
            "edgeLight": AVCaptureDevice.isEdgeLightActive,
        ]
    }

    /// The names of the active effects, for the window and for a report.
    static func names(of effects: [String: Bool]) -> String {
        let active = effects.filter(\.value).keys.sorted()
        return active.isEmpty ? "none" : active.joined(separator: ", ")
    }

    /// Returns after the last frame callback.
    func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        for observation in observations { observation.invalidate() }
        observations = []
        session.stopRunning()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        // No output can add a callback now, so this waits for the last one.
        queue.sync {}
        // No camera captures now: a block from its Center Stage must not stay.
        // shortcut: an observation that is in its handler during this call can report the old state after this line, add a generation count when a run shows it.
        device = nil
        onEffects?([:])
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
