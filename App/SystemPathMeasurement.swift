@preconcurrency import AVFoundation
import CoreGraphics
import CoreML
import IOKit.ps

/// Measures the cost of the system path for each frame: capture, frame preparation, sink, and transport to a client.
/// One process is the producer and the client, so that all times are on one clock. Run: see AGENTS.md.
/// shortcut: the first camera only, add a camera argument for work 0.11 of the roadmap.
enum SystemPathMeasurement {
    /// Seconds before the window starts. Frames of this time are not in the statistics.
    private static let warmUp = 10.0
    /// The throughput criterion uses windows of this length (REQUIREMENTS.md section 3).
    private static let throughputWindow = 60.0

    static func run(seconds text: String) -> Never {
        guard let seconds = Double(text), seconds > 0 else {
            print("usage: --measure <seconds>")
            exit(2)
        }
        // A wrong name must not give a run without the proxies.
        if CommandLine.arguments.contains("--proxies"), proxies == nil {
            print("usage: --proxies <directory> \(InferenceMeasurement.units.map(\.0).joined(separator: "|"))")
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
            print(try measure(seconds: seconds))
            exit(0)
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

    /// The client of the virtual camera that the measurement reads.
    private static func startClient(of virtual: AVCaptureDevice, for recorder: Recorder) throws -> AVCaptureSession {
        let client = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        output.setSampleBufferDelegate(recorder, queue: DispatchQueue(label: "measure.client"))
        try client.addInput(AVCaptureDeviceInput(device: virtual))
        client.addOutput(output)
        client.startRunning()
        return client
    }

    private static func measure(seconds: Double) throws -> String {
        guard let camera = CameraCapture.cameras().first,
            let virtual = AVCaptureDevice(uniqueID: VirtualCamera.deviceID.uuidString)
        else { throw CaptureError.cameraNotFound }
        let recorder = Recorder()
        let sink = SinkProducer()
        let passthrough = try Passthrough(sink: sink, bypass: bypass, proxies: proxies?.models) {
            recorder.published($0)
        }
        let capture = CameraCapture { passthrough.process($0) }
        capture.onEffects = { bypass.set(.centerStage, $0["centerStage"] == true) }
        passthrough.advanceEpoch()
        try sink.start()
        try capture.start(cameraID: camera.id)
        // The stages from the capture timestamp are valid only when that timestamp is on the host clock.
        guard capture.usesHostClock else { throw CaptureError.cannotConfigure }

        let client = try startClient(of: virtual, for: recorder)

        Thread.sleep(forTimeInterval: warmUp)
        let (start, before) = (hostSeconds(), Conditions())
        let thermal = waitWithThermalStates(until: start + seconds)
        let (end, after) = (hostSeconds(), Conditions())
        // The last frames of the window need time to reach the client.
        Thread.sleep(forTimeInterval: 0.5)
        let effects = CameraCapture.names(of: capture.effects)
        client.stopRunning()
        capture.stop()
        passthrough.advanceEpoch()
        sink.stop()

        return [
            "MEASURED \(Date().formatted(.iso8601)), window \(seconds) s after \(warmUp) s of warm-up",
            "camera: \(camera.name), \(VirtualCamera.width) x \(VirtualCamera.height), capture timestamps on the host clock",
            "proxy graphs in the frame path: \(proxies.map { "compute units \($0.name)" } ?? "none"), bypass: \(CommandLine.arguments.contains("--bypass"))",
            "video effects of macOS at the end of the window: \(effects)",
            Conditions.fixed, "start: \(before.text)", "end: \(after.text)",
            "thermal state at the start, after each minute, and at the end: \(FrameStatistics.runs(thermal))",
            recorder.report(start: start, end: end, window: throughputWindow),
            "host outcomes of the complete run: "
                + passthrough.timings.summary().outcomes.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", "),
        ].joined(separator: "\n")
    }
}

func hostSeconds() -> Double {
    CMClockGetTime(CMClockGetHostTimeClock()).seconds
}

/// The times of one published frame, in seconds of the host clock.
struct PublishedFrame {
    let timestamp: CMTime
    /// The capture callback received the frame.
    let arrival: Double
    /// The GPU wrote the output buffer.
    let prepared: Double
    /// The sink accepted the frame.
    let enqueued: Double
    let gpuSeconds: Double
    /// The proxy calls of the frame, when the proxies are in the frame path.
    let proxy: ProxyStage.Times?
}

/// Collects the host times and the client times of each frame. The presentation timestamp links the two.
private final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var published: [Int64: PublishedFrame] = [:]
    /// The first time that the client received each timestamp.
    private var received: [Int64: Double] = [:]
    private var repeated = 0

    /// A timestamp that is not a number gets a key that no published frame has, so the report fails.
    private static func key(_ timestamp: CMTime) -> Int64 {
        timestamp.isNumeric ? Int64((timestamp.seconds * 1e6).rounded()) : .min
    }

    func published(_ frame: PublishedFrame) {
        lock.withLock { published[Self.key(frame.timestamp)] = frame }
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        let now = hostSeconds()
        let key = Self.key(sampleBuffer.presentationTimeStamp)
        lock.withLock {
            // A repeated old frame is not a new frame.
            if received[key] == nil { received[key] = now } else { repeated += 1 }
        }
    }

    func report(start: Double, end: Double, window: Double) -> String {
        let (published, received, repeated) = lock.withLock { (self.published, self.received, self.repeated) }
        let frames = published.filter { $0.value.arrival >= start && $0.value.arrival < end }
        let matched = frames.compactMap { key, frame in received[key].map { (frame, $0) } }
        let clientInWindow = received.filter { $0.value >= start && $0.value < end }
        let unknown = clientInWindow.count { published[$0.key] == nil }
        let receipts = matched.map(\.1)
        let perWindow = FrameStatistics.framesPerWindow(receipts, start: start, end: end, window: window)
        // With the start and the end of the window, so that a time without frames at an edge is a gap too.
        let gap =
            FrameStatistics.longestGap([start] + receipts + [end]).map { String(format: "%.1f ms", $0 * 1000) }
            ?? "none"
        return [
            "frames: published by the host \(frames.count), received by the client with the same timestamp \(matched.count), client frames with an unknown timestamp \(unknown), repeated client frames in the complete run \(repeated)",
            "new client frames in each \(Int(window)) s window: \(perWindow), longest gap between new client frames or an edge of the window: \(gap)",
            // The footprint of the process includes these records.
            "records of the measurement in the complete run: \(published.count) published frames, \(received.count) client frames",
            "stage, ms: p50 / p95 / max",
            line("capture timestamp to capture callback", frames.values.map { $0.arrival - $0.timestamp.seconds }),
            line(
                "frame preparation: capture callback to finished output buffer",
                frames.values.map { $0.prepared - $0.arrival }),
            line("  of that, GPU", frames.values.map(\.gpuSeconds)),
            line("  of that, proxy estimator call", frames.values.compactMap(\.proxy?.estimator)),
            line("  of that, proxy generator call", frames.values.compactMap(\.proxy?.generator)),
            line("  of that, copies between textures and tensors", frames.values.compactMap(\.proxy?.copies)),
            line(
                "sink: finished output buffer to accepted by the sink", frames.values.map { $0.enqueued - $0.prepared }),
            line("capture timestamp to accepted by the sink", frames.values.map { $0.enqueued - $0.timestamp.seconds }),
            line("transport: accepted by the sink to client callback", matched.map { $1 - $0.enqueued }),
            line("complete: capture callback to client callback", matched.map { $1 - $0.arrival }),
            line(
                "frame age at the client: capture timestamp to client callback",
                matched.map { $1 - $0.timestamp.seconds }),
            "published frames that did not reach the client: \(frames.count - matched.count)",
            // The join by timestamp is valid only when the client shows no frame that the host did not publish.
            unknown == 0 && !matched.isEmpty
                ? "PASS: each client frame has the timestamp of a published frame"
                : "FAIL: the client frames do not agree with the published frames",
        ].joined(separator: "\n")
    }

    private func line(_ name: String, _ seconds: [Double]) -> String {
        guard let p50 = FrameStatistics.percentile(seconds, 0.5), let p95 = FrameStatistics.percentile(seconds, 0.95),
            let max = seconds.max()
        else { return "\(name): no frames" }
        return String(format: "%@: %.2f / %.2f / %.2f", name, p50 * 1000, p95 * 1000, max * 1000)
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
