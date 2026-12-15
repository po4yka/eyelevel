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
            let result = try measure(seconds: seconds, request: request)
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

    private static func measure(seconds: Double, request: CaptureRequest) throws -> MeasurementReport {
        let camera = try request.camera(in: CameraCapture.cameras())
        guard let virtual = AVCaptureDevice(uniqueID: VirtualCamera.deviceID.uuidString)
        else { throw CaptureError.cameraNotFound }
        let recorder = Recorder()
        let sink = SinkProducer()
        let passthrough = try Passthrough(
            sink: sink, bypass: bypass, size: request.mode.size, proxies: proxies?.models,
            onPublished: recorder.published)
        let capture = CameraCapture { passthrough.process($0) }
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
            try capture.start(cameraID: camera.id, mode: request.mode)
            guard capture.usesHostClock else { throw CaptureError.session("Capture does not use the host clock.") }
            let client = try CameraClient(device: virtual, delegate: recorder, label: "measure.client")
            readings = Readings(seconds: seconds, capture: capture, client: client)
        }

        if case .failed(let reason) = capture.finalStatus { throw CaptureError.session(reason) }
        let report = recorder.report(start: readings.start, end: readings.start + seconds, window: throughputWindow)
        let text = [
            "MEASURED \(Date().formatted(.iso8601)), window \(seconds) s after \(warmUp) s of warm-up",
            "camera: \(camera.name), publication \(VirtualCamera.width) x \(VirtualCamera.height), capture timestamps on the host clock",
            capture.configuration, capture.firstFrame,
            "proxy graphs in the frame path: \(proxies.map { "compute units \($0.name)" } ?? "none"), bypass: \(CommandLine.arguments.contains("--bypass"))",
            "video effects of macOS at the end of the window: \(readings.snapshot.effects)",
            Conditions.fixed, "start: \(readings.before.text)", "end: \(readings.snapshot.conditions.text)",
            "thermal state at the start, after each minute, and at the end: \(FrameStatistics.runs(readings.thermal))",
            report.text,
            "host outcomes of the complete run: " + outcomes(passthrough.timings),
        ].joined(separator: "\n")
        return MeasurementReport(text: text, valid: report.valid)
    }
}

/// Collects the host times and the client times of each frame. The presentation timestamp links the two.
private final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var measurement = FrameMeasurement()

    func published(_ frame: PublishedFrame) {
        lock.withLock { measurement.publish(frame) }
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        let now = hostSeconds()
        lock.withLock { measurement.receive(sampleBuffer.presentationTimeStamp, at: now) }
    }

    func report(start: Double, end: Double, window: Double) -> MeasurementReport {
        lock.withLock { measurement }.report(start: start, end: end, window: window)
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
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = result == KERN_SUCCESS ? "\(info.phys_footprint / 1_048_576) MiB" : "not read"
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
