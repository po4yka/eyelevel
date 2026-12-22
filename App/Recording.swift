@preconcurrency import AVFoundation
import Foundation

/// The launch modes of the recorder: `--record <directory> <seconds> [--targets <count>]` and `--verify <stream directory>`.
/// A recording has the face of the user. It runs only on this explicit command, and the directory must be one that Git ignores (DATA_AND_TRAINING.md section 1).
enum Recording {
    static func record(arguments: [String]) {
        let all = CommandLine.arguments
        let scenario: RecordingScenario?
        do { scenario = try RecordingScenario.parse(all) } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
        let count =
            scenario.map { String($0.steps.count) }
            ?? all.firstIndex(of: "--targets").map { all.dropFirst($0 + 1).first ?? "" }
        guard arguments.count >= 2, let limits = RecordingLimits(seconds: arguments[1], targets: count) else {
            print(
                "usage: --record <directory> <seconds up to 86400> [--targets <count up to \(RecordingLimits.maxTargets)>]"
            )
            exit(2)
        }
        if let scenario, limits.seconds <= scenario.minimumSeconds {
            print("FAIL: allow more than \(scenario.minimumSeconds) seconds for the steps, answers and breaks")
            exit(2)
        }
        let request: CaptureRequest
        let directory: URL
        do {
            try RecordingParent.prepare()
            request = try CaptureRequest(arguments: all)
            directory = try RecordingLimits.directory(arguments[0])
            if let index = all.firstIndex(of: "--session-day") {
                guard let scenario, let day = all.dropFirst(index + 1).first,
                    directory.deletingLastPathComponent().lastPathComponent == "gaze"
                else { throw RecorderError.file("Expected a guided session under data/gaze.") }
                try GuidedCatalog.check(
                    directory.deletingLastPathComponent(), day: day, split: scenario.split, seconds: limits.seconds)
            }
            if all.contains("--camera-profile-sha256") { _ = try LensProfile.read(all) }
            try limits.checkDay(arguments: all)
            try preflight(directory, request.mode.size, limits.seconds, arguments: all)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
        start(request, directory: directory, limits: limits, scenario: scenario)
    }

    private static func preflight(_ directory: URL, _ size: CaptureSize, _ seconds: Double, arguments: [String]) throws
    {
        if arguments.contains("--chat-control"), !arguments.contains("--session-day") {
            throw RecorderError.file("Chat control requires a guided session.")
        }
        try ChatCapture.checkStart(directory)
        let audio = SoundSource.selected(arguments)
        let screen = arguments.contains("--record-screen")
        let extra = (screen ? ScreenTrack.budget(seconds) : 0) + RecordingAudio.budget(seconds, count: audio.count)
        try RecordingSpace.check(
            directory, required: RecordingSpace.required(size: size, seconds: seconds, additionalBytes: extra))
        if (screen || audio.contains(.system)) && !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            throw RecorderError.file("Allow Screen Recording in System Settings and restart Eyelevel.")
        }
    }

    private static func start(
        _ request: CaptureRequest, directory: URL, limits: RecordingLimits, scenario: RecordingScenario?
    ) {
        let granted = DispatchSemaphore(value: 0)
        if CommandLine.arguments.contains(SoundSource.microphone.flag) {
            AVCaptureDevice.requestAccess(for: .audio) { _ in granted.signal() }
            granted.wait()
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                print("FAIL: Allow microphone access in System Settings.")
                exit(1)
            }
        }
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            else { throw CaptureError.cameraNotFound }
            let camera = try request.camera(in: request.devices())
            try RecordingParent.check()
            try limits.checkDay(arguments: CommandLine.arguments)
            try ChatCapture.checkStart(directory)
            let session = try createSession(in: directory)
            let run = try RecordingRun(
                camera: camera, mode: request.mode, session: session, limits: limits, scenario: scenario)
            if let targets = limits.targets {
                FixationRecording.run(run, session: session, targets: targets, scenario: scenario)
            }
            while run.window.contains(hostSeconds()) {
                if let failure = run.failure { return end(run, failure: failure) }
                Thread.sleep(forTimeInterval: min(0.05, max(0, run.window.deadline - hostSeconds())))
            }
            end(run)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func createSession(in directory: URL) throws -> URL {
        guard try RecordingLimits.directory(directory.path).path == directory.path else {
            throw RecorderError.file("the recording path changed")
        }
        let name = Date().formatted(.iso8601.timeSeparator(.omitted).dateSeparator(.omitted))
        let session = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try RecordingLimits.directory(directory.path).path == directory.path else {
            throw RecorderError.file("the recording path changed")
        }
        try FileManager.default.createDirectory(
            at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return session
    }

    static func verify(arguments: [String]) {
        guard let path = arguments.first else {
            print("usage: --verify <stream directory>")
            exit(2)
        }
        finish(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Chat capture returns to AppKit until the report has been published. Other modes exit here.
    static func end(
        _ run: RecordingRun, failure: String? = nil, log: TargetLog? = nil,
        stopped: () -> Void = {}
    ) {
        do {
            print(try run.stop(failure: failure, log: log))
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        stopped()
        finish(run.stream, recording: true)
    }

    private static func reportTargets(_ events: [TargetEvent]) {
        let delays = events.compactMap { $0.timing }.map { ($0.presentedSeconds - $0.requestedSeconds) * 1000 }
        if let p95 = FrameStatistics.percentile(delays, 0.95), let maximum = delays.max() {
            print(String(format: "request to display, ms: p95 %.3f, max %.3f", p95, maximum))
        }
        func count(_ test: (TargetEvent) -> Bool) -> Int { events.filter(test).count }
        print(
            "timed steps completed \(count { $0.kind == .completed }), steps started \(count { $0.kind == .shown }), correct answers \(count { $0.kind == .answered && $0.isCorrect }), "
                + "wrong answers \(count { $0.kind == .answered && !$0.isCorrect }), without an answer \(count { $0.kind == .timeout || $0.kind == .ended }), "
                + "interrupted \(count { $0.kind == .interrupted })"
        )
    }

    /// Runs the bit-exact test on a stream and ends the process.
    private static func finish(_ stream: URL, recording: Bool = false) {
        do {
            let scenario = recording ? try RecordingScenario.parse(CommandLine.arguments) : nil
            let day = CommandLine.arguments.firstIndex(of: "--session-day")
            let report: FrameStreamReader.Report
            if let scenario {
                let session = stream.deletingLastPathComponent()
                let folder = day == nil ? session : session.deletingLastPathComponent()
                if CommandLine.arguments.contains("--chat-control") {
                    try ChatCapture(folder: folder).mark("verifying")
                }
                report = try RecordingReport.verify(stream, plan: scenario, folder: folder)
            } else {
                report = try FrameStreamReader(directory: stream).verify()
            }
            if report.metadata?.screen != nil { print("Verified screen and camera on the host clock.") }
            for track in report.metadata?.audio ?? [] {
                print(
                    "Verified \(track.source.title): \(track.frames) frames, \(track.silence) padded, \(track.trimmed) trimmed."
                )
            }
            if let events = report.events { reportTargets(events) }
            print("bit-exact test: \(report.frames) frames, \(report.failed) with a difference \(report.examples)")
            print(report.captureReport)
            let passed = report.usable
            if passed, let index = day, let scenario {
                try GuidedCatalog.finish(
                    report, stream: stream, scenario: scenario, day: CommandLine.arguments[index + 1])
            }
            if CommandLine.arguments.contains("--chat-control"), let scenario, let key = report.metadata?.mode.cameraKey
            {
                let folder = stream.deletingLastPathComponent().deletingLastPathComponent()
                return ChatCapture(folder: folder).finish(plan: scenario, key: key, completion: exitWithReport)
            }
            exitWithReport(.success(passed))
        } catch {
            exitWithReport(.failure(error))
        }
    }

    private static func exitWithReport(_ result: Result<Bool, Error>) {
        do {
            let passed = try result.get()
            print(passed ? "PASS" : "FAIL")
            exit(passed ? 0 : 1)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}

/// One recording of one camera, from the start of the capture to its report. Only the main thread uses it.
final class RecordingRun: @unchecked Sendable {
    let stream: URL
    private var context: RecordingContext
    private let shutdown: RecordingShutdown
    private let camera: CameraChoice
    private var sink: RecordingSink { shutdown.sink }
    private let capture: CameraCapture
    let window: RecordingWindow

    var liveQuality: LiveQualityState? { sink.monitor?.snapshot() }
    var lastFrameTime: Double? { sink.latestFrameTime }

    func pause(at time: Double) {
        context.remainingSeconds = window.pause(at: time)
    }

    var failure: String? { sink.failure(capture.status) ?? shutdown.screen?.failure }
    var sessionID: UUID { sink.writer.sessionID }
    var usesHostClock: Bool { capture.usesHostClock }

    init(camera: CameraChoice, mode: CaptureMode, session: URL, limits: RecordingLimits, scenario: RecordingScenario?)
        throws
    {
        let seconds = limits.seconds
        var context = RecordingContext(
            selector: camera.id, configuration: "", hostClock: false,
            started: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current)), seconds: seconds,
            plannedTargets: limits.targets)
        try context.configure(CommandLine.arguments)
        self.camera = camera
        stream = session.appendingPathComponent(
            String(camera.name.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : "-" }))
        window = RecordingWindow(start: hostSeconds(), seconds: seconds)
        let monitor = scenario.map { LiveRecordingQuality(split: $0.split, channel: QualityChannel.inherited()) }
        let sink = try RecordingSink(directory: stream, window: window, monitor: monitor)
        let sources = SoundSource.selected(CommandLine.arguments)
        let display = CommandLine.arguments.contains("--record-screen")
        let audio = sources.isEmpty ? nil : try AudioRecorder(sources, directory: stream, sink: sink, window: window)
        let screen =
            display || sources.contains(.system)
            ? try ScreenRecorder(
                directory: stream, camera: sink,
                window: window, recordsDisplay: display, audio: sources.contains(.system) ? audio : nil) : nil
        shutdown = RecordingShutdown(sink: sink, screen: screen, audio: audio)
        capture = sink.makeCapture()
        self.context = context
        do {
            try RecordingParent.check()
            try screen?.start()
            try RecordingParent.check()
            try audio?.start()
            try RecordingParent.check()
            try start(camera, mode: mode)
        } catch {
            window.stop(at: hostSeconds())
            shutdown.abort()
            throw error
        }
    }

    private func start(_ camera: CameraChoice, mode: CaptureMode) throws {
        try capture.start(cameraID: camera.id, mode: mode)
        do {
            try RecordingParent.check()
            if (shutdown.screen != nil || shutdown.audio != nil) && !capture.usesHostClock {
                throw RecorderError.file("Synchronized recording requires host-clock camera timestamps.")
            }
            context.configuration = capture.configuration
            context.activeFormat = capture.activeFormat
            context.hostClock = capture.usesHostClock
            if let profile = context.profile,
                try JSONDecoder().decode(LensProfile.self, from: Data(profile.utf8)).mode.activeFormat
                    != capture.activeFormat
            {
                throw RecorderError.file("camera format mismatch")
            }
        } catch {
            window.stop(at: hostSeconds())
            capture.stop()
            throw error
        }
    }

    /// Stop callbacks before closing any file, including the target log.
    func stop(failure: String?, log: TargetLog?) throws -> String {
        window.stop(at: hostSeconds())
        capture.stop()
        try shutdown.finish(status: capture.finalStatus, failure: failure, log: log, context: context)
        let elapsed = hostSeconds() - window.start
        let writer = sink.writer
        let megabyte = 1_048_576.0
        // A rate needs two frames. Do not print a value that the run did not measure.
        let span = sink.arrivals.map { $0.last - $0.first }.flatMap { $0 > 0 ? $0 : nil }
        func rate(_ count: Double) -> String { span.map { String(format: "%.2f", count / $0) } ?? "not measured" }
        func milliseconds(_ seconds: Double?) -> String {
            seconds.map { String(format: "%.2f", $0 * 1000) } ?? "not measured"
        }
        func percentile(_ value: Double) -> String {
            milliseconds(FrameStatistics.percentile(sink.appendSeconds, value))
        }
        return [
            capture.configuration, capture.firstFrame,
            "camera frames before first display \(sink.preRollFrames), drops before first display \(sink.preRollDrops)",
            "peak reserved recording bytes \(sink.peakReservation)",
            "peak reserved encoded bytes \(sink.peakEncodedBytes)",
            "RECORDED \(camera.name) to \(stream.path)",
            String(
                format: "frames %d in %.1f s with camera start and stop, dropped frames %d", writer.frames, elapsed,
                writer.dropped),
            "frames per second from the first to the last stored frame: \(rate(Double(writer.frames - 1)))",
            String(
                format: "raw %.1f MiB, stored %.1f MiB, ratio %.2f, MiB per second: %@",
                Double(writer.rawBytes) / megabyte, Double(writer.storedBytes) / megabyte,
                Double(writer.rawBytes) / Double(max(writer.storedBytes, 1)),
                rate(Double(writer.storedBytes) / megabyte * Double(writer.frames - 1) / Double(max(writer.frames, 1)))),
            "arrival to storage, last up to 3600 frames, ms: p50 / p95 / max \(percentile(0.5)) / \(percentile(0.95)) / \(milliseconds(sink.appendSeconds.max()))",
        ].joined(separator: "\n")
    }
}
