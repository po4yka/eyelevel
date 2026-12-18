@preconcurrency import AVFoundation
import CoreImage
import Vision

/// The capture callback only replaces the pending sample. Count every camera timestamp, even when Vision is busy.
final class PreviewSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var cadence = PreviewCadence()
    private var arrival = 0.0

    func receive(_ sample: CMSampleBuffer) {
        lock.withLock {
            pending = sample.imageBuffer
            arrival = hostSeconds()
            cadence.observe(sample.presentationTimeStamp.seconds)
        }
    }

    func drop() {
        lock.withLock { cadence.drop() }
    }

    struct Sample {
        let buffer: CVPixelBuffer
        let cadence: PreviewCadence
        let time: Double
    }

    func take() -> Sample? {
        lock.withLock {
            defer { pending = nil }
            return pending.map { Sample(buffer: $0, cadence: cadence, time: arrival) }
        }
    }
}

enum CameraPreview {
    private static func requestAccess(_ setup: RecordingSetup) async throws {
        try Task.checkCancellation()
        if setup.microphone {
            guard await AVCaptureDevice.requestAccess(for: .audio), AVCaptureDevice.default(for: .audio) != nil
            else {
                throw LocalFailure("Allow microphone access and connect the default input.")
            }
            try Task.checkCancellation()
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw LocalFailure("Allow camera access for Eyelevel in System Settings → Privacy & Security → Camera.")
        }
        try Task.checkCancellation()
    }

    @concurrent static func run(
        _ setup: RecordingSetup, settings: RecordingContext, publish: @MainActor @Sendable (PreviewFrame) -> Void
    )
        async throws
    {
        let mode = try CaptureRequest(arguments: setup.cameraOptions).mode
        try await requestAccess(setup)
        let samples = PreviewSamples()
        let capture = CameraCapture(onFrame: { sample, _ in samples.receive(sample) }, onDrop: { _ in samples.drop() })
        try capture.start(cameraID: setup.cameraID, mode: mode)
        defer { capture.stop() }
        guard capture.usesHostClock else { throw LocalFailure("Select a camera that uses the host clock.") }
        let lens = try checkedLens(settings, capture: capture, size: mode.size)
        let context = CIContext()
        var analysis = PreviewAnalysis()
        var hold = PositionHold()
        while !Task.isCancelled {
            switch capture.status {
            case .failed(let reason): throw LocalFailure(reason)
            case .interrupted: throw LocalFailure("Camera interrupted. Restart the preview.")
            case .waiting, .running: break
            }
            guard let sample = samples.take() else {
                try await Task.sleep(for: .milliseconds(12))
                continue
            }
            let effects = capture.observedEffects
            if let lens, CameraModeKey.lensEffects(effects) != lens {
                throw LocalFailure("Camera effects changed. Restart the preview.")
            }
            let image = try render(sample.buffer, size: mode.size, context: context)
            let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
            try Task.checkCancellation()
            var result = analysis.inspect(
                PreviewFrame(
                    image: image, faces: faces.count, cadence: sample.cadence, effects: effects, time: sample.time),
                faces: faces)
            result.hold = hold.update(
                result.faceBox != nil && result.canStart(at: hostSeconds()) ? result.faceBox : nil, head: result.head,
                at: result.time)
            await publish(result)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func render(_ buffer: CVPixelBuffer, size: CaptureSize, context: CIContext) throws -> CGImage {
        let image = CIImage(cvPixelBuffer: buffer)
        guard size.accepts(buffer),
            let result = context.createCGImage(
                image, from: image.extent, format: .RGBA8,
                colorSpace: CGColorSpaceCreateDeviceRGB())
        else { throw LocalFailure("Unexpected camera image format.") }
        return result
    }

    private static func checkedLens(
        _ settings: RecordingContext, capture: CameraCapture, size: CaptureSize
    ) throws -> [String: Bool]? {
        guard let profile = settings.profile else { return nil }
        let key = CameraModeKey(
            cameraKey: CameraModeKey.key(settings.selector), configuration: capture.configuration,
            width: size.width, height: size.height, pixelFormat: VirtualCamera.pixelFormat,
            effects: capture.observedEffects, zoom: settings.zoom, activeFormat: capture.activeFormat)
        try LensProfile.check(profile, mode: key)
        return CameraModeKey.lensEffects(key.effects)
    }
}
