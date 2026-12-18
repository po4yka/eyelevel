@preconcurrency import AVFoundation
import CoreImage
import Foundation

struct LiveGazePlan: Sendable {
    var candidates = [GazeCandidate]()
    let profile: GazeProfile
    let display: TargetSession
    let camera: CameraModeKey
    let mode: CaptureMode
    let lens: NormalizationCamera?

    init(profile: GazeProfile, metadata: CameraMetadata, display: TargetSession) throws {
        let key = metadata.mode
        guard !profile.instrument, !metadata.synthetic, metadata.hostClock, display.captureTimestampsOnHostClock,
            metadata.sessionID == display.sessionID, UUID(uuidString: profile.session) == metadata.sessionID,
            key.cameraKey == profile.camera, let format = key.activeFormat, format.index >= 0,
            key.pixelFormat == VirtualCamera.pixelFormat,
            let size = CaptureSize.allCases.first(where: { $0.width == key.width && $0.height == key.height }),
            display.widthPixels > 0, display.heightPixels > 0
        else { throw LocalFailure("Use a personal map with a recorded camera format and display.") }
        self.profile = profile
        self.display = display
        camera = key
        mode = CaptureMode(size: size, index: format.index)
        lens = try metadata.profile.map { try JSONDecoder().decode(NormalizationCamera.self, from: Data($0.utf8)) }
    }

    func check(_ capture: CameraCapture) throws {
        guard capture.usesHostClock, camera.activeFormat == capture.activeFormat,
            camera.configuration == capture.configuration, camera.effects == capture.observedEffects
        else {
            throw LocalFailure("Camera format, timing or effects differ from calibration. Restore the original setup.")
        }
    }
}

struct LiveGazeReading: Sendable {
    struct Eye: Sendable {
        let state: IrisReading.State
        fileprivate(set) var point: CGPoint?
        var measurement: GazeStabilizer.Eye? {
            guard let point, let quality else { return nil }
            return .init(point: point, quality: quality)
        }
        let quality: Double?

        init(_ reading: IrisReading, map: GazeProfile.Eye, geometry: [Double]) {
            state = reading.state
            guard reading.state == .visible, let fit = reading.fit else {
                point = nil
                quality = nil
                return
            }
            let m = map.matrix
            var x = fit.u * m[0][0] + fit.v * m[1][0] + m[2][0]
            var y = fit.u * m[0][1] + fit.v * m[1][1] + m[2][1]
            for (value, row) in zip(geometry, m.dropFirst(3)) {
                x += value * row[0]
                y += value * row[1]
            }
            point = x.isFinite && y.isFinite ? CGPoint(x: x, y: y) : nil
            quality = fit.quality
        }
    }

    private(set) var right, left: Eye
    let reset: Bool

    var measurement: GazeStabilizer.Frame {
        .init(time: timestamp, reset: reset, right: right.measurement, left: left.measurement)
    }

    func stabilized(using filter: inout GazeStabilizer) -> Self {
        let output = filter.update(measurement)
        var result = self
        result.right.point = output.right
        result.left.point = output.left
        return result
    }
    var activeMap: String?
    let headIssue: String?
    let phase: BlinkPhase
    let faces: Int
    let timestamp: Double
    let index: Int
    let latencyMS: Double

    var paired: CGPoint? {
        guard let a = right.point, let b = left.point else { return nil }
        return CGPoint(x: a.x / 2 + b.x / 2, y: a.y / 2 + b.y / 2)
    }

    func current(at time: Double) -> Bool { (0...0.25).contains(time - timestamp) }

    var state: String {
        if faces == 0 { return "No face" }
        if faces != 1 { return "Multiple faces" }
        if [.closed, .closing, .prolonged].contains(phase) { return "Blink" }
        if let headIssue { return headIssue }
        guard let paired else {
            return right.point == nil && left.point == nil ? "Eyes unavailable" : "One eye visible"
        }
        return (0...1).contains(paired.x) && (0...1).contains(paired.y) ? "Tracking" : "Off screen"
    }

    init(
        eyes: IrisFrame, profile: GazeProfile, faces: Int, index: Int, timestamp: Double, reset: Bool = false,
        selection: GazeSelection.Result? = nil
    ) {
        self.reset = reset
        let blink = [BlinkPhase.closed, .closing, .prolonged].contains(eyes.phase)
        let geometry = eyes.head ?? []
        let profile = selection?.selected?.profile ?? profile
        activeMap = selection?.selected?.label
        if let issue = selection?.issue {
            headIssue = issue
        } else if let bounds = profile.head, !bounds.contains(geometry) {
            headIssue = geometry.isEmpty ? "Head landmarks unavailable" : "Outside calibrated head range"
        } else {
            headIssue = nil
        }
        let suppressed: IrisReading? =
            faces != 1 || headIssue != nil ? IrisReading(state: .missing) : (blink ? IrisReading(state: .blink) : nil)
        right = Eye(suppressed ?? eyes.right.reading, map: profile.right, geometry: geometry)
        left = Eye(suppressed ?? eyes.left.reading, map: profile.left, geometry: geometry)
        phase = eyes.phase
        self.faces = faces
        self.index = index
        self.timestamp = timestamp
        latencyMS = (hostSeconds() - timestamp) * 1000
    }
}

/// One reader owns the detector. Camera callbacks replace only the pending frame.
final class LiveGazeInput: @unchecked Sendable {
    struct Frame {
        let buffer: CVPixelBuffer
        let time: Double
        let index: Int
        let reset: Bool
    }

    private let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var arrivals: AsyncStream<Void> { signal.stream }
    private let lock = NSLock()
    private var pending: Frame?
    private var count = 0
    private var lastTime: Double?
    private var loss = false
    private var failure: String?

    func receive(_ sample: CMSampleBuffer) {
        lock.withLock {
            guard failure == nil else { return }
            let time = sample.presentationTimeStamp.seconds
            guard let buffer = sample.imageBuffer, time.isFinite else {
                pending = nil
                loss = true
                return
            }
            let gap = lastTime.map { time <= $0 || time - $0 > 1.6 * VirtualCamera.frameDuration.seconds } ?? true
            pending = Frame(buffer: buffer, time: time, index: count, reset: gap || loss || pending?.reset == true)
            count += 1
            lastTime = time
            loss = false
        }
        signal.continuation.yield(())
    }

    func drop() {
        lock.withLock {
            loss = true
            pending = nil
        }
    }

    func fail(_ message: String) {
        lock.withLock {
            failure = failure ?? message
            pending = nil
        }
        signal.continuation.finish()
    }

    var error: String? { lock.withLock { failure } }

    func take() -> Frame? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}

struct LiveGazeDetector {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var iris = PlayerIris()
    private var previous: Double?
    private var processed = 0
    private var selector = GazeSelection()

    mutating func measure(_ frame: LiveGazeInput.Frame, plan: LiveGazePlan) async throws -> LiveGazeReading {
        let image = CIImage(cvPixelBuffer: frame.buffer)
        guard plan.mode.size.accepts(frame.buffer),
            let source = context.createCGImage(
                image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { throw LocalFailure("Unexpected gaze frame format.") }
        let landmarks = try await DetectorLandmarks.detect(source)
        try Task.checkCancellation()
        let reset = frame.reset || previous.map { frame.time - $0 > 0.1 || frame.time <= $0 } != false
        var eyes = iris.process(
            source, eyes: landmarks.eyes, timing: .init(index: processed, time: frame.time, reset: reset),
            camera: plan.lens)
        eyes.head = landmarks.head
        previous = frame.time
        processed += 1
        var selection: GazeSelection.Result?
        if !plan.candidates.isEmpty {
            let light = landmarks.faceBox.flatMap { LightingSample(source, face: $0) }.flatMap(GazeLight.init)
            let supported = plan.candidates.filter { $0.profile.head?.contains(landmarks.head ?? []) ?? true }
            selection = selector.update(light, at: frame.time, candidates: supported)
            if supported.isEmpty && selection?.selected == nil {
                selection?.issue =
                    landmarks.head == nil ? "Head landmarks unavailable" : "Outside calibrated head range"
            }
        }
        return LiveGazeReading(
            eyes: eyes, profile: plan.profile, faces: landmarks.faces,
            index: frame.index, timestamp: frame.time, reset: reset, selection: selection)
    }

    @concurrent static func run(
        _ input: LiveGazeInput, plan: LiveGazePlan,
        publish: @MainActor @Sendable (LiveGazeReading) -> Void
    ) async throws {
        var detector = Self()
        for await _ in input.arrivals {
            try Task.checkCancellation()
            guard let frame = input.take() else { continue }
            let result = try await detector.measure(frame, plan: plan)
            try Task.checkCancellation()
            if input.error == nil { await publish(result) }
        }
    }
}
