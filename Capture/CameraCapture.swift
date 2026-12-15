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
    private var monitor = CaptureMonitor()
    private var notifications: [NSObjectProtocol] = []
    private var observations: [NSKeyValueObservation] = []

    /// Gets the state of the video effects after the start and at each change, on a thread of the system. Set it before `start`.
    var onEffects: (@Sendable ([String: Bool]) -> Void)?

    /// Invalidate the frame epoch before the monitor clears its last effects.
    var onDrain: (@Sendable () -> Void)?
    private(set) var finalStatus: CaptureMonitor.Status?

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

    private var size = CaptureSize.hd
    private(set) var configuration = ""
    private(set) var firstFrame = ""

    func start(cameraID: String, mode: CaptureMode = CaptureMode()) throws {
        finalStatus = nil
        guard cameraID != VirtualCamera.deviceID.uuidString, let device = AVCaptureDevice(uniqueID: cameraID) else {
            throw CaptureError.cameraNotFound
        }
        let formats = device.formats
        let index = try mode.select(from: formats.map(CaptureMode.available))
        let format = formats[index]
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        try session.attach(input, output: output)
        size = mode.size
        firstFrame = ""
        self.device = device
        observe(device)
        do {
            try activate(format, on: device)
        } catch {
            stop()
            throw error
        }
        configuration =
            "active \(size.rawValue):\(index), device subtype \(format.formatDescription.mediaSubType.rawValue), min/max duration \(device.activeVideoMinFrameDuration.seconds)/\(device.activeVideoMaxFrameDuration.seconds) s"
        output.setSampleBufferDelegate(self, queue: queue)
        if case .failed(let reason) = status {
            stop()
            throw CaptureError.session(reason)
        }
    }

    private func activate(_ format: AVCaptureDevice.Format, on device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        guard Self.setRate(device) else { throw CaptureError.cannotConfigure }
        session.startRunning()
        guard device.activeFormat == format, Self.rateMatches(device) else {
            throw CaptureError.session("The session changed the capture format or frame duration.")
        }
    }

    /// Read only from the owner of the session.
    var status: CaptureMonitor.Status {
        monitor.status(running: session.isRunning, now: ProcessInfo.processInfo.systemUptime)
    }

    var observedEffects: [String: Bool] { monitor.effects }

    private func observe(_ device: AVCaptureDevice) {
        let monitor = CaptureMonitor(handler: onEffects)
        self.monitor = monitor
        let center = NotificationCenter.default
        let runtimeError = AVCaptureSession.runtimeErrorNotification
        let resumed = AVCaptureSession.interruptionEndedNotification
        notifications = [
            center.addObserver(forName: runtimeError, object: session, queue: nil) { event in
                let error = event.userInfo?[AVCaptureSessionErrorKey] as? NSError
                monitor.fail(error?.localizedDescription ?? "The camera session failed.")
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { _ in
                monitor.fail("The camera disconnected.")
            },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { _ in
                monitor.interrupt(true)
            },
            center.addObserver(forName: resumed, object: session, queue: nil) { _ in
                monitor.interrupt(false)
            },
        ]
        observations = [
            Self.watch(\.isCenterStageActive, on: device, monitor),
            Self.watch(\.isPortraitEffectActive, on: device, monitor),
            Self.watch(\.isStudioLightActive, on: device, monitor),
            Self.watch(\.isBackgroundReplacementActive, on: device, monitor),
            Self.watch(\.reactionEffectsInProgress, on: device, monitor),
        ]
        monitor.refresh { Self.effects(of: device) }
    }

    /// Without this, the camera can decrease its frame rate for a longer exposure in low light. Returns false when the active format does not support the frame duration of the source profile.
    static func holdFrameRate(of device: AVCaptureDevice) -> Bool {
        guard (try? device.lockForConfiguration()) != nil else { return false }
        defer { device.unlockForConfiguration() }
        return setRate(device)
    }

    private static func setRate(_ device: AVCaptureDevice) -> Bool {
        guard CaptureMode.supportsRate(device.activeFormat) else { return false }
        device.activeVideoMinFrameDuration = VirtualCamera.frameDuration
        device.activeVideoMaxFrameDuration = VirtualCamera.frameDuration
        return rateMatches(device)
    }

    private static func rateMatches(_ device: AVCaptureDevice) -> Bool {
        device.activeVideoMinFrameDuration == VirtualCamera.frameDuration
            && device.activeVideoMaxFrameDuration == VirtualCamera.frameDuration
    }

    private static func watch<Value>(
        _ keyPath: KeyPath<AVCaptureDevice, Value>, on device: AVCaptureDevice,
        _ monitor: CaptureMonitor
    ) -> NSKeyValueObservation {
        device.observe(keyPath) { device, _ in monitor.refresh { effects(of: device) } }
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
        finalStatus = status
        monitor.stop {
            drainSession()
            // A queued buffer can fail validation while the session drains.
            if let reason = monitor.failureReason { finalStatus = .failed(reason) }
            onDrain?()
        }
    }

    private func drainSession() {
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications = []
        for observation in observations { observation.invalidate() }
        observations = []
        session.stopRunning()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        // No output can add a callback now, so this waits for the last one.
        queue.sync {}
        device = nil
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard let buffer = sampleBuffer.imageBuffer else { return onFrame(sampleBuffer) }
        guard size.accepts(buffer) else {
            monitor.fail(
                "Expected \(size.rawValue), received \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)), \(CaptureColor.description(of: buffer))."
            )
            return
        }
        if firstFrame.isEmpty {
            firstFrame =
                "delivered \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)), \(CaptureColor.description(of: buffer))"
        }
        monitor.frame(at: ProcessInfo.processInfo.systemUptime)
        onFrame(sampleBuffer)
    }

    func captureOutput(_: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        onDrop?(sampleBuffer)
    }
}

enum CaptureError: LocalizedError {
    case session(String)
    case cameraNotFound
    case cannotConfigure

    var errorDescription: String? {
        switch self {
        case .session(let reason): reason
        case .cameraNotFound: "The camera is not available."
        case .cannotConfigure: "The capture session does not accept the selected configuration."
        }
    }
}
