import SwiftUI

struct CameraControls: View {
    @Bindable var model: AppModel
    let workspace: Workspace
    private var reserved: Bool { workspace.wizard.busy }
    let settings: Bool

    private var bypass: some View {
        Section("Bypass") {
            Toggle("Publish the source frame", isOn: $model.isBypassed)
            // The window is not active when the shortcut comes, and macOS draws the switch of such a window without color.
            LabeledContent("State") { Text(LocalizedStringKey(model.isBypassed ? "On" : "Off")) }
            LabeledContent("Shortcut to start the bypass") { Text(LocalizedStringKey(model.shortcutStatus)) }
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
            if settings {
                InterfaceSettings()
                preferences
            } else {
                Section("Stream") {
                    if model.cameras.isEmpty {
                        Text("No camera available. Connect a camera to start a stream.")
                        Button("Refresh cameras", action: model.refreshCameras)
                    } else {

                        Picker("Camera", selection: $model.cameraID) {
                            ForEach(model.cameras) { Text($0.name).tag($0.id) }
                        }
                        .disabled(model.isRunning || model.isChanging)
                    }
                    LabeledContent("State") { Text(LocalizedStringKey(model.streamStatus)) }
                    if reserved { Text("The recording wizard has the camera.") }
                    Button(model.isRunning ? "Stop" : "Start virtual camera") {
                        Task { if model.isRunning { await model.stop() } else { await model.start() } }
                    }
                    .disabled(model.isChanging || reserved || (!model.isRunning && model.cameraID.isEmpty))
                }
                LiveGazeView(model: model, workspace: workspace)
                if model.gaze.run?.publish != false { bypass }
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }

    @ViewBuilder private var preferences: some View {
        Section("Camera Extension") {
            LabeledContent("State") { Text(LocalizedStringKey(model.extensionStatus)) }
            HStack {
                Button("Activate", action: model.activate)
                Button("Deactivate", action: model.deactivate)
            }
        }

        Section("Keyboard") {
            LabeledContent("Navigate") { Text(LocalizedStringKey("Command–1 through Command–9")) }
            LabeledContent("Open Local Player", value: "Shift–Command–P")
            LabeledContent("Start bypass") { Text(LocalizedStringKey(model.shortcutStatus)) }
        }
    }
}
