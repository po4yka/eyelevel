import SwiftUI
import UniformTypeIdentifiers

struct WizardView: View {
    let workspace: Workspace
    let model: AppModel
    @Bindable var wizard: RecordingWizard

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let problem = wizard.problem {
                Label(AppText.text(problem), systemImage: "exclamationmark.triangle").textSelection(.enabled).padding()
            }
            switch wizard.stage {
            case .scenario: RecordPlan(workspace: workspace, model: model)
            case .setup: SetupView(model: model, wizard: wizard)
            case .preview: PreviewView(wizard: wizard)
            case .stopping: ProgressView("Closing preview…").frame(maxHeight: .infinity)
            case .recording:
                ProgressView(
                    wizard.setup.recordScreen
                        ? "Recording and verifying camera and display… Press P to pause capture or Esc to finish."
                        : "Recording and verifying… Press P to pause capture or Esc to finish."
                ).frame(maxHeight: .infinity)
            case .finished:
                if let report = wizard.report, let folder = wizard.folder {
                    RecordingResultView(report: report, folder: folder, workspace: workspace, model: model)
                } else {
                    result
                }
            }
        }.onDisappear { wizard.leave() }
    }

    private var header: some View {
        let step =
            switch wizard.stage {
            case .scenario: 1
            case .setup: 2
            case .preview, .stopping: 3
            case .recording, .finished: 4
            }
        return HStack {
            ForEach(
                Array(["Scenario", "Camera", "Preview", wizard.stage == .finished ? "Report" : "Record"].enumerated()),
                id: \.offset
            ) { index, label in
                if index > 0 { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                Label(
                    LocalizedStringKey(label),
                    systemImage: index + 1 < step ? "checkmark.circle.fill" : "\(index+1).circle.fill"
                )
                .foregroundStyle(index + 1 == step ? Color.white : Color.secondary)
                .fontWeight(index + 1 == step ? .semibold : .regular)
                .padding(.horizontal, 6).padding(.vertical, 5).background(
                    index + 1 == step ? InterfaceStyle.badge : Color.clear, in: InterfaceStyle.selection
                )
                .accessibilityAddTraits(index + 1 == step ? .isSelected : [])
            }
        }.padding()
    }

    private var result: some View {
        VStack(spacing: 16) {
            Label(
                wizard.saved ? "Recording verified" : "Recording failed",
                systemImage: wizard.saved ? "checkmark.circle" : "exclamationmark.triangle"
            ).font(.title2)

            if let folder = wizard.folder {
                Text(folder.path).textSelection(.enabled).foregroundStyle(.secondary)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            Button("New session") { wizard.newSession() }
        }.padding().frame(maxHeight: .infinity)
    }
}

private struct SetupView: View {
    let model: AppModel
    @Bindable var wizard: RecordingWizard

    var body: some View {
        Form {
            if let indices = wizard.setup.plan.sourceSteps {
                Section("Repeat missing steps") {
                    LabeledContent(
                        wizard.setup.plan.name.title,
                        value: AppText.format("%lld steps · %@", indices.count, AppText.text(wizard.setup.plan.split)))
                    Text("This creates a new session. Check the camera and conditions again.")
                }
            }
            if wizard.setup.collectionID != nil {
                Text("Collection · \(wizard.setup.position) · \(wizard.setup.lighting) · \(wizard.setup.distance) mm")
            }
            if wizard.setup.requiredLens != nil {
                Text("Select the original lens profile under Calibration and geometry to resume.")
            }
            camera
            conditions
            audio
            storage
            if model.isRunning || model.isChanging { Text("Stop the live stream before preview.") }
        }.formStyle(.grouped)
        HStack {
            Button("Back", action: wizard.back)
            Spacer()
            Button("Start camera preview", action: wizard.preview).buttonStyle(.borderedProminent)
                .disabled(
                    model.isRunning || model.isChanging || wizard.setup.root == nil
                        || !wizard.formats.contains(wizard.setup.format) || !wizard.setup.validDuration
                        || wizard.setup.placement?.valid(for: wizard.setup.position) == false)
        }.padding()
    }

    private var conditions: some View {
        Section("Session conditions") {
            Group {
                TextField("Camera position", text: $wizard.setup.position, prompt: Text("Front, above, left…"))
                TextField("Lighting", text: $wizard.setup.lighting, prompt: Text("Optional"))
                TextField("Distance in mm", text: $wizard.setup.distance, prompt: Text("Measured, optional"))
            }.disabled(wizard.setup.collectionID != nil)
            PlacementControl(
                label: $wizard.setup.position, placement: $wizard.setup.placement,
                distance: Double(wizard.setup.distance), root: wizard.setup.root,
                camera: wizard.setup.cameraID.isEmpty ? "" : CameraModeKey.key(wizard.setup.cameraID),
                locked: wizard.setup.collectionID != nil
            )
            .onChange(of: wizard.setup.placement) { wizard.setup.corners = "" }
            calibration
        }
    }
    @ViewBuilder private var restSettings: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let budget = wizard.restBudget(minutes: wizard.setup.breakMinutes, now: hostSeconds())
            if budget < wizard.setup.breakMinutes * 60 {
                Text("Time until the next rest: \(budget) seconds").foregroundStyle(.orange)
            }
        }
        Text(
            "Rest for one minute between sessions to reset the reminder. Time in recent sessions counts toward the limit."
        ).font(.caption)
        Stepper(
            "Pause capture for rest after \(wizard.setup.breakMinutes) min", value: $wizard.setup.breakMinutes,
            in: 1...60)
    }

    private var storage: some View {
        Section("Local storage") {
            Toggle("Record the entire main display with the camera", isOn: $wizard.setup.recordScreen)
            if wizard.setup.recordScreen {
                Text(
                    "Includes windows and notifications during Space prompts. P ends capture. Close private content before you start."
                )
            }
            Button("Choose data folder or SD card…") { select(folder: true) }.disabled(wizard.setup.collectionID != nil)
            space
            restSettings
            TextField("Time limit in seconds", text: $wizard.setup.seconds)
            if !wizard.setup.validDuration {
                Label(
                    "Allow time for all steps and breaks. Use a whole number up to 86400.",
                    systemImage: "exclamationmark.triangle")
            }
            if wizard.setup.customSeconds != nil {
                Button("Use suggested limit (\(wizard.setup.suggestedSeconds) s)") {
                    wizard.setup.customSeconds = nil
                }
            }
            if let bytes = wizard.setup.bytes {
                LabeledContent(
                    "Required with reserve",
                    value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            }
        }
    }

    private var audio: some View {
        Section("Audio · optional") {
            Toggle("System audio", isOn: $wizard.setup.systemAudio)
            Toggle("Default microphone", isOn: $wizard.setup.microphone)
            if !wizard.setup.sources.isEmpty {
                Text(
                    "Audio continues during Space prompts and stops with P. Get consent from everyone whose voice you record."
                )
            }
        }
    }

    @ViewBuilder private var space: some View {
        if let root = wizard.setup.root {
            Text(root.appendingPathComponent("gaze").path).textSelection(.enabled)
            if let available = try? RecordingSpace.available(root) {
                LabeledContent(
                    "Available", value: ByteCountFormatter.string(fromByteCount: available, countStyle: .file))
                if let required = wizard.setup.bytes, available < required {
                    Label("Free space or reduce the duration or resolution.", systemImage: "exclamationmark.triangle")
                }
            } else {
                Label(
                    "Reconnect the recording volume or choose another folder.", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private var camera: some View {
        Section("One camera · 30 fps") {
            Picker("Camera", selection: $wizard.setup.cameraID) {
                Text("Choose camera").tag("")
                if !wizard.setup.cameraID.isEmpty, !model.cameras.contains(where: { $0.id == wizard.setup.cameraID }) {
                    Text("Selected camera unavailable").tag(wizard.setup.cameraID)
                }
                ForEach(model.cameras) { Text($0.name).tag($0.id) }
            }.disabled(wizard.setup.collectionID != nil && !wizard.setup.cameraID.isEmpty).onChange(
                of: wizard.setup.cameraID
            ) {
                wizard.setup.format = wizard.defaultFormat
                wizard.setup.placement = nil
                wizard.setup.corners = ""
            }
            if wizard.formats.isEmpty {
                Text("Select a camera with a supported HD or Full HD format.")
                Button("Refresh cameras", action: model.refreshCameras)
            } else {
                if !wizard.formats.contains(wizard.setup.format) {
                    Text("Select an available format before preview.")
                }
                Picker("Format and device index", selection: $wizard.setup.format) {
                    if !wizard.formats.contains(wizard.setup.format) { Text("Choose format").tag(wizard.setup.format) }
                    ForEach(wizard.formats, id: \.self) { Text($0) }
                }
            }
        }
    }

    private var calibration: some View {
        DisclosureGroup("Calibration and geometry") {
            TextField("Zoom setting", text: $wizard.setup.zoom)
            TextField(
                "Screen corners in mm", text: $wizard.setup.corners,
                prompt: Text("x,y,z for top left, top right, bottom left"))
            Button("Choose lens profile…") { select(folder: false) }
            if let profile = wizard.setup.profile {
                Text(profile.lastPathComponent)
                Button("Remove profile") { wizard.setup.profile = nil }
            }
        }
    }

    private func select(folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.canCreateDirectories = folder
        if folder {
            panel.message = AppText.text(
                "Choose a data folder or an SD card. Eyelevel creates Eyelevel/data on the card.")
        } else {
            panel.allowedContentTypes = [.json]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard folder else {
            wizard.setup.profile = url
            return
        }
        do {
            wizard.setup.root = try RecordingLimits.dataFolder(url)
            wizard.problem = nil
        } catch {
            wizard.setup.root = nil
            wizard.problem = error.localizedDescription
        }
    }
}
