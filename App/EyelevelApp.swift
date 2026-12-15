import AVFoundation
import SwiftUI

@main
enum Main {
    static func main() {
        if let flag = CommandLine.arguments.firstIndex(of: "--check") {
            ClientCheck.run(expectation: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--pattern") {
            PatternRun.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure-avatar") {
            AvatarMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if CommandLine.arguments.contains("--camera-functions") {
            CameraFunctions.run()
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--capture-formats") {
            CaptureFormatMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--eye-size") {
            EyeSizeMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--measure") {
            SystemPathMeasurement.run(seconds: CommandLine.arguments.dropFirst(flag + 1).first ?? "")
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
}

struct EyelevelApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Eyelevel", id: "main") {
            ContentView(model: model)
        }
        .windowResizability(.contentSize)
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
    @ObservationIgnored private let sink = SinkProducer()
    @ObservationIgnored private let bypass = BypassSwitch()
    // The shortcut only starts the bypass. The end of a bypass is a soft transition (REQ-10), which is not built.
    @ObservationIgnored private lazy var hotKey = BypassHotKey { [weak self] in self?.isBypassed = true }
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var passthrough: Passthrough?
    @ObservationIgnored private var capture: CameraCapture?

    func refreshCameras() {
        cameras = CameraCapture.cameras()
        if !cameras.contains(where: { $0.id == cameraID }) {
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
        // A second selection of Start during the permission request must not configure the same session.
        guard !isStarting, !isRunning else { return }
        isStarting = true
        defer { isStarting = false }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            streamStatus = "No camera permission"
            return
        }
        do {
            let passthrough = try passthrough ?? Passthrough(sink: sink, bypass: bypass)
            let capture = capture ?? CameraCapture { passthrough.process($0) }
            (self.passthrough, self.capture) = (passthrough, capture)
            capture.onEffects = { [bypass, weak self] effects in
                // On the thread of the callback, so that the next frame sees the block.
                bypass.set(.centerStage, effects["centerStage"] == true)
                Task { @MainActor in self?.effects = effects }
            }
            // Before the sink starts: a frame from before this start must not reach the new stream.
            passthrough.advanceEpoch()
            try sink.start()
            try capture.start(cameraID: cameraID)
            isRunning = true
            streamStatus = "Running"
        } catch {
            stop()
            streamStatus = error.localizedDescription
        }
    }

    func stop() {
        capture?.stop()
        passthrough?.advanceEpoch()
        sink.stop()
        isRunning = false
        streamStatus = "Stopped"
    }

    func refreshSummary() {
        summary = passthrough?.timings.summary() ?? summary
    }
}

struct ContentView: View {
    @Bindable var model: AppModel

    private var bypass: some View {
        Section("Bypass") {
            Toggle("Publish the source frame", isOn: $model.isBypassed)
            // The window is not active when the shortcut comes, and macOS draws the switch of such a window without color.
            LabeledContent("State", value: model.isBypassed ? "On" : "Off")
            LabeledContent("Shortcut to start the bypass", value: model.shortcutStatus)
            LabeledContent("Active video effects of macOS", value: CameraCapture.names(of: model.effects))
            if model.effects["centerStage"] == true {
                Text(
                    "No correction: Center Stage is active. It changes the camera geometry. Stop it in the video menu of macOS."
                )
            }
        }
    }

    var body: some View {
        Form {
            Section("Camera Extension") {
                LabeledContent("State", value: model.extensionStatus)
                HStack {
                    Button("Activate", action: model.activate)
                    Button("Deactivate", action: model.deactivate)
                }
            }
            Section("Stream") {
                Picker("Camera", selection: $model.cameraID) {
                    ForEach(model.cameras) { Text($0.name).tag($0.id) }
                }
                .disabled(model.isRunning)
                LabeledContent("State", value: model.streamStatus)
                Button(model.isRunning ? "Stop" : "Start") {
                    if model.isRunning { model.stop() } else { Task { await model.start() } }
                }
                .disabled(model.cameraID.isEmpty)
            }
            bypass
            Section("Frames") {
                ForEach(FrameOutcome.allCases, id: \.self) { outcome in
                    LabeledContent(outcome.rawValue, value: "\(model.summary.outcomes[outcome, default: 0])")
                }
            }
            Section("Stage time of the last 900 frames, p50 / p95, ms. Not a measurement") {
                ForEach(model.summary.stages, id: \.name) { stage in
                    LabeledContent(stage.name, value: String(format: "%.2f / %.2f", stage.p50, stage.p95))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .monospacedDigit()
        .task {
            model.registerShortcut()
            model.refreshCameras()
            while !Task.isCancelled {
                model.refreshSummary()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
