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
                mode(Array(CommandLine.arguments.dropFirst(index + 1)))
            }
        }
        EyelevelApp.main()
    }

    @MainActor private static func playerCommands() {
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
    @State private var model = AppModel()
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("Eyelevel", id: "main") {
            ContentView(model: model, workspace: workspace)
        }
        .defaultSize(width: 1060, height: 720)
        .windowResizability(.contentMinSize)
        .commands { WorkspaceCommands(workspace: workspace) }
        Window("Local Player", id: "player") { PlayerView(model: workspace.player) }
            .defaultLaunchBehavior(.suppressed)
            .defaultSize(width: 1100, height: 700)
    }
}

/// All blocking setup and teardown run on this actor, away from the UI and the bypass shortcut.
private actor CameraStream {
    private let sink = SinkProducer()
    private var passthrough: Passthrough?
    private var capture: CameraCapture?

    func start(cameraID: String, bypass: BypassSwitch) throws -> Timings {
        let passthrough = try passthrough ?? Passthrough(sink: sink, bypass: bypass)
        self.passthrough = passthrough
        let capture = CameraCapture { passthrough.processCapture($0, newerQueued: $1) }
        capture.onEffects = { effects in
            bypass.set(.centerStage, effects["centerStage"] == true)
        }
        capture.onDrain = { passthrough.advanceEpoch() }
        passthrough.advanceEpoch()
        do {
            try sink.start()
            try capture.start(cameraID: cameraID)
            self.capture = capture
            return passthrough.timings
        } catch {
            stop()
            throw error
        }
    }

    func snapshot() -> (CaptureMonitor.Status, [String: Bool])? {
        guard let capture else { return nil }
        guard !sink.stalled else {
            let cause = "The camera extension stopped reading frames. Start the stream again, or open Eyelevel again."
            return (.failed(cause), capture.observedEffects)
        }
        return (capture.status, capture.observedEffects)
    }

    func stop() {
        capture?.stop()
        capture = nil
        sink.stop()
    }
}

@MainActor
@Observable
final class AppModel {
    var extensionStatus = "Not requested"
    var streamStatus = "Stopped"
    var cameras: [CameraChoice] = []
    var cameraID = ""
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

    func start() async {
        guard !isChanging, !isRunning else { return }
        isChanging = true
        defer {
            isChanging = false
            if !isRunning { refreshCameras() }
        }
        streamStatus = "Starting"
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            streamStatus = "No camera permission"
            return
        }
        do {
            timings = try await stream.start(cameraID: cameraID, bypass: bypass)
            isRunning = true
            streamStatus = "Waiting for frames"
            // Keep supervision active even when the window is closed.
            supervisor = Task { [weak self, stream] in
                while !Task.isCancelled, let (status, effects) = await stream.snapshot() {
                    guard !Task.isCancelled, let self else { return }
                    self.effects = effects
                    switch status {
                    case .waiting: self.streamStatus = "Waiting for frames"
                    case .running: self.streamStatus = "Running"
                    case .interrupted: self.streamStatus = "Interrupted"
                    case .failed(let reason):
                        await self.stop(reason: reason)
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            streamStatus = error.localizedDescription
        }
    }

    func stop(reason: String = "Stopped") async {
        guard !isChanging, isRunning else { return }
        isChanging = true
        supervisor?.cancel()
        supervisor = nil
        streamStatus = "Stopping"
        await stream.stop()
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
