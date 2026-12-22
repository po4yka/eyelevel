import AVFoundation
import Combine
import SwiftUI

@main
enum Main {
    static func main() {
        ScenarioCommand.handle(CommandLine.arguments)
        if CommandLine.arguments.contains("--check-target-timing") { TargetTimingCheck.run() }
        playerCommands()
        if LocalRun.requested(CommandLine.arguments) {
            LocalRun.run(Array(CommandLine.arguments.dropFirst()))
        }
        cameraCommands()
        if let flag = CommandLine.arguments.firstIndex(of: "--check") {
            ClientCheck.run(expectation: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--pattern") {
            PatternRun.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure-avatar") {
            AvatarMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure") {
            SystemPathMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure-proxy-memory") {
            ProxyMemory.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure-inference") {
            InferenceMeasurement.run(arguments: Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        for (flag, mode) in [("--record", Recording.record), ("--verify", Recording.verify)] {
            if let index = CommandLine.arguments.firstIndex(of: flag) {
                return mode(Array(CommandLine.arguments.dropFirst(index + 1)))
            }
        }
        EyelevelApp.main()
    }

    @MainActor private static func playerCommands() {
        if CommandLine.arguments.dropFirst().first == "--stabilize-gaze" {
            GazeReplay.run(Array(CommandLine.arguments.dropFirst(2)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-reliability") {
            TrackingCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)), mode: .reliability)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-tracking") {
            TrackingCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-irises") {
            IrisCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-blinks") {
            BlinkCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-normalization") {
            NormalizationCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--check-player") {
            PlayerCheck.run(Array(CommandLine.arguments.dropFirst(flag + 1)))
        }
        if CommandLine.arguments.contains("--player") { PlayerApp.main() }
    }

    private static func cameraCommands() {
        if CommandLine.arguments.contains("--list-cameras") { CaptureMode.list() }
        if CommandLine.arguments.contains("--camera-functions") {
            CameraFunctions.run()
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--capture-formats") {
            CaptureFormatMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--eye-size") {
            EyeSizeMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
    }
}

struct EyelevelApp: App {
    @AppStorage(AppText.languageKey) private var language = "system"
    @State private var model = AppModel()
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("Eyelevel", id: "main") {
            ContentView(model: model, workspace: workspace).eyelevelWindow()
        }
        .defaultSize(width: 1060, height: 720)
        .windowResizability(.contentMinSize)
        .commands { WorkspaceCommands(workspace: workspace) }
        Window(Text(verbatim: AppText.text("Local Player", language: language)), id: "player") {
            PlayerView(model: workspace.player, accuracy: workspace.accuracy).eyelevelWindow()
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1100, height: 700)
    }
}

/// All blocking setup and teardown run on this actor, away from the UI and the bypass shortcut.
private actor CameraStream {
    private let sink = SinkProducer()
    private var passthrough: Passthrough?
    private var capture: CameraCapture?

    func start(cameraID: String, bypass: BypassSwitch, gaze: LiveGazeRun?) throws -> Timings? {
        let mode = gaze?.plan.mode ?? CaptureMode()
        let publish = gaze?.publish ?? true
        let pipeline = try publish ? Passthrough(sink: sink, bypass: bypass, size: mode.size) : nil
        passthrough = pipeline
        let capture = CameraCapture(
            onFrame: { sample, newer in
                pipeline?.processCapture(sample, newerQueued: newer)
                gaze?.input.receive(sample)
            }, onDrop: gaze.map { session in { @Sendable _ in session.input.drop() } })
        capture.onEffects = { effects in
            bypass.set(.centerStage, effects["centerStage"] == true)
            if let gaze, !effects.isEmpty, effects != gaze.plan.camera.effects {
                gaze.input.fail("Camera effects changed. Restore the calibrated settings.")
            }
        }
        capture.onDrain = { pipeline?.advanceEpoch() }
        pipeline?.advanceEpoch()
        do {
            if publish { try sink.start() }
            try capture.start(cameraID: cameraID, mode: mode)
            self.capture = capture
            try gaze?.plan.check(capture)
            return pipeline?.timings
        } catch {
            stop()
            throw error
        }
    }

    func snapshot() -> (CaptureMonitor.Status, [String: Bool])? {
        guard let capture else { return nil }
        guard passthrough == nil || !sink.stalled else {
            let cause = "The camera extension stopped reading frames. Start the stream again, or open Eyelevel again."
            return (.failed(cause), capture.observedEffects)
        }
        return (capture.status, capture.observedEffects)
    }

    func stop() {
        capture?.stop()
        capture = nil
        sink.stop()
        passthrough = nil
    }
}

@MainActor
@Observable
final class AppModel {
    var extensionStatus = "Not requested"
    var streamStatus = "Stopped"
    var cameras: [CameraChoice] = []
    var cameraID = ""
    let gaze = LiveGazeMonitor()
    var publishing: Bool { isRunning && (gaze.run?.publish ?? true) }
    var isRunning = false
    var summary = TimingSummary()
    /// Bypass: the host publishes the source frame without correction.
    var isBypassed = false { didSet { bypass.set(.user, isBypassed) } }
    /// The state of the macOS video effects on the camera of the stream.
    var effects: [String: Bool] = [:]
    var shortcutStatus = "Not registered"

    @ObservationIgnored private lazy var activator = ExtensionActivator { [weak self] in self?.extensionStatus = $0 }
    @ObservationIgnored private let stream = CameraStream()
    @ObservationIgnored private let bypass = BypassSwitch()
    // The shortcut only starts the bypass. The end of a bypass is a soft transition (REQ-10), which is not built.
    @ObservationIgnored private lazy var hotKey = BypassHotKey { [weak self] in self?.isBypassed = true }
    private(set) var isChanging = false
    @ObservationIgnored private var timings: Timings?
    @ObservationIgnored private var supervisor: Task<Void, Never>?

    func refreshCameras() {
        cameras = CameraCapture.cameras()
        if !isRunning, !isChanging, !cameras.contains(where: { $0.id == cameraID }) {
            cameraID = cameras.first?.id ?? ""
        }
    }

    func registerShortcut() {
        let status = hotKey.register()
        shortcutStatus = status == noErr ? BypassHotKey.name : "Not available, status \(status)"
    }

    func activate() { activator.activate() }
    func deactivate() { activator.deactivate() }

    @ObservationIgnored private var gazeStart: Task<Void, Never>?

    func startGaze(_ calibration: GazeCalibration, fit: LibrarySession, publish: Bool) {
        guard gazeStart == nil, !isRunning, !isChanging else { return }
        gazeStart = Task {
            defer { gazeStart = nil }
            await start(calibration: calibration, fit: fit, publish: publish)
        }
    }

    var startingGaze: Bool { isChanging && gazeStart != nil }

    func closeGaze() {
        gazeStart?.cancel()
        if gaze.run != nil { Task { await stop() } }
    }

    func start(calibration: GazeCalibration? = nil, fit: LibrarySession? = nil, publish: Bool = true) async {
        guard !isChanging, !isRunning else { return }
        isChanging = true
        defer {
            isChanging = false
            if !isRunning { refreshCameras() }
        }
        do {
            var tracking: LiveGazeRun?
            if let calibration {
                streamStatus = "Checking calibration"
                guard let fit, fit.camera == CameraModeKey.key(cameraID) else {
                    throw LocalFailure("Select the camera used for calibration.")
                }
                let plan = try await calibration.livePlan(fit: fit)
                let run = LiveGazeRun(plan: plan, publish: publish)
                guard run.displayMatches else {
                    throw LocalFailure("Restore the calibrated primary display and resolution.")
                }
                tracking = run
            }
            try Task.checkCancellation()
            streamStatus = "Starting"
            guard await AVCaptureDevice.requestAccess(for: .video) else { throw LocalFailure("No camera permission") }
            try Task.checkCancellation()
            timings = try await stream.start(cameraID: cameraID, bypass: bypass, gaze: tracking)
            if Task.isCancelled {
                await stream.stop()
                throw CancellationError()
            }
            summary = TimingSummary()
            if let tracking { gaze.begin(tracking) }
            isRunning = true
            streamStatus = "Waiting for frames"
            supervise()
        } catch is CancellationError {
            streamStatus = "Stopped"
        } catch {
            streamStatus = error.localizedDescription
        }
    }

    private func supervise() {
        supervisor = Task { [weak self, stream] in
            while !Task.isCancelled, let (status, effects) = await stream.snapshot() {
                guard !Task.isCancelled, let self else { return }
                self.effects = effects
                if let reason = self.gaze.check() {
                    await self.stop(reason: reason)
                    return
                }
                switch status {
                case .waiting: self.streamStatus = "Waiting for frames"
                case .running: self.streamStatus = self.publishing ? "Running" : "Tracking locally"
                case .interrupted:
                    if self.gaze.run != nil {
                        await self.stop(reason: "Camera interrupted. Restart gaze tracking.")
                        return
                    }
                    self.streamStatus = "Interrupted"
                case .failed(let reason):
                    await self.stop(reason: reason)
                    return
                }
                try? await Task.sleep(for: .milliseconds(self.gaze.run == nil ? 1000 : 100))
            }
        }
    }

    func stop(reason: String = "Stopped") async {
        guard !isChanging, isRunning else { return }
        isChanging = true
        supervisor?.cancel()
        supervisor = nil
        streamStatus = "Stopping"
        await stream.stop()
        await gaze.end()
        if timings == nil { summary = TimingSummary() }
        effects = [:]
        isRunning = false
        isChanging = false
        streamStatus = reason
        refreshCameras()
    }

    func refreshSummary() {
        summary = timings?.summary() ?? summary
    }
}

struct PlayerApp: App {
    @AppStorage(AppText.languageKey) private var language = "system"
    @State private var model = PlayerModel()
    var body: some Scene {
        Window(Text(verbatim: AppText.text("Local Player", language: language)), id: "player") {
            PlayerView(model: model).eyelevelWindow()
                .onAppear { NSApp.activate() }
        }
        .defaultSize(width: 1100, height: 700)
    }
}
