@preconcurrency import AVFoundation
import CoreGraphics
import CoreML
import IOKit.ps

/// Measures the cost of the system path for each frame: capture, frame preparation, sink, and transport to a client.
/// One process is the producer and the client, so that all times are on one clock. Run: see AGENTS.md.
enum SystemPathMeasurement {
    /// Seconds before the window starts. Frames of this time are not in the statistics.
    private static let warmUp = 10.0
    /// The throughput criterion uses windows of this length (REQUIREMENTS.md section 3).
    private static let throughputWindow = 60.0

    static func run(seconds text: String) -> Never {
        guard let seconds = BenchmarkDuration.seconds(text) else {
            print("usage: --measure <seconds>")
            exit(2)
        }
        // A wrong name must not give a run without the proxies.
        if CommandLine.arguments.contains("--proxies"), proxies == nil {
            print("usage: --proxies <directory> \(InferenceMeasurement.units.map(\.0).joined(separator: "|"))")
            exit(2)
        }
        if CommandLine.arguments.contains("--stress-path") && (proxies == nil || bypass.cause != nil) {
            print("FAIL: --stress-path needs --proxies and must start without bypass")
            exit(2)
        }
        let request: CaptureRequest
        do { request = try CaptureRequest(arguments: CommandLine.arguments) } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
        let granted = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            print("FAIL: no camera permission")
            exit(1)
        }
        do {
            let memory = MemorySampler()
            let result = try measure(seconds: seconds, request: request)
            _ = memory.finish()
            print(result.text)
            exit(result.exitStatus)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    /// The argument `--bypass` starts the run in bypass.
    private static let bypass: BypassSwitch = {
        let bypass = BypassSwitch()
        bypass.set(.user, CommandLine.arguments.contains("--bypass"))
        return bypass
    }()

    /// The arguments `--proxies <directory> <compute units>` put the proxy graphs into the frame path.
    private static var proxies: (name: String, models: (directory: URL, units: MLComputeUnits))? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--proxies"), arguments.count > flag + 2,
            let unit = InferenceMeasurement.units.first(where: { $0.0 == arguments[flag + 2] })
        else { return nil }
        return (unit.0, (URL(fileURLWithPath: arguments[flag + 1], isDirectory: true), unit.1))
    }

    /// One thermal state at the start, after each minute, and at the end shows the thermal behavior of a long run.
    private static func waitWithThermalStates(until end: Double) -> [String] {
        var thermal = [Conditions.thermalState]
        while hostSeconds() < end {
            Thread.sleep(forTimeInterval: min(60, end - hostSeconds()))
            thermal.append(Conditions.thermalState)
        }
        return thermal
    }

    private struct Readings {
        let start: Double
        let before: Conditions
        let thermal: [String]
        let snapshot: WindowSnapshot<Conditions>

        init(seconds: Double, capture: CameraCapture, client: CameraClient) {
            Thread.sleep(forTimeInterval: warmUp)
            start = hostSeconds()
            before = Conditions()
            thermal = waitWithThermalStates(until: start + seconds)
            snapshot = WindowSnapshot(effects: CameraCapture.names(of: capture.effects), conditions: Conditions()) {
                Thread.sleep(forTimeInterval: 0.5)
                client.stop()
            }
        }
    }

    private static func outcomes(_ timings: Timings) -> String {
        timings.summary().outcomes.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", ")
    }

    private static func stream(
        _ seconds: Double, input: (id: String, mode: CaptureMode), sink: SinkProducer,
        pipeline passthrough: Passthrough, recorder: Recorder
    ) throws -> (CameraCapture, Readings) {
        guard let virtual = AVCaptureDevice(uniqueID: VirtualCamera.deviceID.uuidString)
        else { throw CaptureError.cameraNotFound }
        let stressInput = CommandLine.arguments.contains("--stress-path")
        let capture = CameraCapture { sample, newerQueued in
            let arrival = hostSeconds()
            passthrough.processCapture(sample, newerQueued: newerQueued)
            let count = recorder.captured(sample.presentationTimeStamp, at: arrival)
            if stressInput && count == 120 { Thread.sleep(forTimeInterval: 0.45) }
        }
        capture.onEffects = { bypass.set(.centerStage, $0["centerStage"] == true) }
        capture.onDrain = { passthrough.advanceEpoch() }
        passthrough.advanceEpoch()
        try sink.start()
        let readings: Readings
        do {
            defer {
                capture.stop()
                sink.stop()
            }
            try capture.start(cameraID: input.id, mode: input.mode)
            guard capture.usesHostClock else { throw CaptureError.session("Capture does not use the host clock.") }
            let client = try CameraClient(device: virtual, delegate: recorder, label: "measure.client")
            readings = Readings(seconds: seconds, capture: capture, client: client)
        }

        if case .failed(let reason) = capture.finalStatus { throw CaptureError.session(reason) }
        return (capture, readings)
    }

    private static func measure(seconds: Double, request: CaptureRequest) throws -> MeasurementReport {
        let camera = try request.camera(in: request.devices())
        // Allow for warm-up, client startup and drain. Bound the initial reservation for day-long runs.
        let duration = min(seconds, 3600) + warmUp + throughputWindow
        let recorder = Recorder(capacity: Int((duration / VirtualCamera.frameDuration.seconds).rounded(.up)))
        let sink = SinkProducer()
        let stress =
            CommandLine.arguments.contains("--stress-path") ? MeasurementStress(sink: sink, bypass: bypass) : nil
        let profile = Timings(observed: stress?.observe)
        let output: any FrameSink = stress.map { $0 as any FrameSink } ?? sink
        let passthrough = try Passthrough(
            sink: output, bypass: bypass, size: request.mode.size, proxies: proxies?.models,
            profile: profile, onPublished: recorder.published)
        let (capture, readings) = try stream(
            seconds, input: (camera.id, request.mode), sink: sink, pipeline: passthrough, recorder: recorder)
        _ = try passthrough.drain(recorder.inputCount)
        if let error = profile.error { throw CaptureError.session(error) }
        try stress?.verify(passthrough.timings.summary().outcomes)
        let report = recorder.report(
            start: readings.start, end: readings.start + seconds, window: throughputWindow,
            bypass: CommandLine.arguments.contains("--bypass"))
        let text = [
            "MEASURED \(Date().formatted(.iso8601)), window \(seconds) s after \(warmUp) s of warm-up",
            "camera: \(camera.name), publication \(VirtualCamera.width) x \(VirtualCamera.height), capture timestamps on the host clock",
            capture.configuration, capture.firstFrame, capture.dropReport,
            "proxy graphs in the frame path: \(proxies.map { "compute units \($0.name)" } ?? "none"), bypass: \(CommandLine.arguments.contains("--bypass"))",
            "video effects of macOS at the end of the window: \(readings.snapshot.effects)",
            Conditions.fixed, "start: \(readings.before.text)", "end: \(readings.snapshot.conditions.text)",
            "thermal state at the start, after each minute, and at the end: \(FrameStatistics.runs(readings.thermal))",
            TimingSummary.report(profile.summary().stages), report.text,
            stress == nil
                ? "normal run" : "stress verified: delayed inference, sink rejection, three bypass cycles and recovery",
            "host outcomes of the complete run: " + outcomes(passthrough.timings),
        ].joined(separator: "\n")
        return MeasurementReport(text: text, valid: report.valid)
            .failing(hostOutcomes: passthrough.timings.summary().outcomes)
    }
}

/// Collects the host times and the client times of each frame. The presentation timestamp links the two.
private final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var measurement: FrameMeasurement
    private var wrongProfile = 0

    init(capacity: Int) {
        measurement = FrameMeasurement(capacity: capacity)
    }

    var inputCount: Int { lock.withLock { measurement.inputCount } }

    func captured(_ timestamp: CMTime, at time: Double) -> Int {
        lock.withLock {
            measurement.capture(timestamp, at: time)
            return measurement.inputCount
        }
    }

    func published(_ frame: PublishedFrame) {
        lock.withLock { measurement.publish(frame) }
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        let now = hostSeconds()
        lock.withLock {
            guard let buffer = sampleBuffer.imageBuffer, CaptureSize.hd.accepts(buffer) else {
                wrongProfile += 1
                return
            }
            measurement.receive(
                sampleBuffer.presentationTimeStamp, at: now, publication: PublicationTime.read(sampleBuffer))
        }
    }

    func captureOutput(_: AVCaptureOutput, didDrop sample: CMSampleBuffer, from _: AVCaptureConnection) {
        let value =
            CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            as? String
        let reason: FrameMeasurement.ClientDrop
        if value == kCMSampleBufferDroppedFrameReason_FrameWasLate as String {
            reason = .late
        } else if value == kCMSampleBufferDroppedFrameReason_OutOfBuffers as String {
            reason = .buffers
        } else if value == kCMSampleBufferDroppedFrameReason_Discontinuity as String {
            reason = .discontinuity
        } else {
            reason = .other
        }
        lock.withLock { measurement.drop(sample.presentationTimeStamp, reason: reason) }
    }

    func report(start: Double, end: Double, window: Double, bypass: Bool) -> MeasurementReport {
        let (frames, errors) = lock.withLock { (measurement, wrongProfile) }
        guard errors == 0 else {
            return MeasurementReport(
                text: "FAIL: \(errors) client frames outside the publication profile", valid: false)
        }
        return frames.report(start: start, end: end, window: window, bypass: bypass)
    }
}

/// The test conditions that REQUIREMENTS.md sections 3 and 3.1 tell to record.
struct Conditions {
    let text: String

    init() {
        let thermal = Self.thermalState
        let power = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo().takeRetainedValue())
            .takeUnretainedValue()
        // Other work on the machine changes the result, so the report states the load.
        var load = [Double](repeating: 0, count: 1)
        getloadavg(&load, 1)
        let footprint = ProcessMemory.footprint.map { "\($0 / 1_048_576) MiB" } ?? "not read"
        text =
            "thermal state \(thermal), power \(power), Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled), load average of 1 minute \(String(format: "%.1f", load[0])), footprint of the measurement process \(footprint)"
    }

    static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    /// The conditions that do not change in a run.
    static var fixed: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(8, &displays, &displayCount)
        let sizes = displays.prefix(Int(displayCount)).map { "\(CGDisplayPixelsWide($0)) x \(CGDisplayPixelsHigh($0))" }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return
            "machine \((String(bytes: model.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8) ?? "unknown")), \(ProcessInfo.processInfo.operatingSystemVersionString), build \(build), displays \(sizes)"
    }
}
