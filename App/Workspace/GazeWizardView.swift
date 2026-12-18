import SwiftUI
import UniformTypeIdentifiers

struct GazeWizardView: View {
    let workspace: Workspace
    @Bindable var model: GazeCalibration

    private var library: SessionLibrary { workspace.library }
    private var fits: [LibrarySession] { library.rows.filter { $0.canFit(instrument: model.instrument) } }
    private var fit: LibrarySession? { fits.first { $0.id == model.fitURL } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "scope").font(.title)
                VStack(alignment: .leading) {
                    Text("Gaze calibration").font(.title2.bold())
                    Text(model.saved == nil ? "1 of 2 · Fit each eye" : "2 of 2 · Check a different day")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { model.presented = false }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }.padding()
            Divider()
            Form {
                if let saved = model.saved, let fit {
                    summary(saved)
                    evaluation(fit)
                    geometry
                } else {
                    calibration
                    if !model.instrument {
                        GazeSetupPicker(
                            calibration: workspace.calibration, library: workspace.library,
                            draft: workspace.wizard.setup)
                    }
                }
                inputs
            }.formStyle(.grouped).disabled(model.busy)
            Divider()
            footer
        }
        .frame(minWidth: 570, idealWidth: 650, minHeight: 480, idealHeight: 620)
        .interactiveDismissDisabled(model.busy)
        .onChange(of: library.loading, initial: true) {
            if !library.loading && library.problem == nil { model.synchronize(library.rows) }
        }
    }

    @ViewBuilder private var inputs: some View {
        Section("Local files") {
            HStack {
                Button("Choose data…", action: library.choose)
                if let root = library.root {
                    Text(root.path).truncationMode(.middle).lineLimit(1)
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { library.refresh(root) }.labelStyle(.iconOnly)
                }
                if library.loading { ProgressView().controlSize(.small) }
            }.disabled(library.loading)
            if let problem = library.problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Choose Training…") { chooseTraining() }
                Text(model.training?.path ?? AppText.text("Select the trusted Eyelevel Training folder."))
                    .lineLimit(1).truncationMode(.middle)
            }
            Text(
                "Calibration runs local Python code and the app’s iris detector. Set up the environment once with uv sync --project Training."
            )
            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    @ViewBuilder private var calibration: some View {
        Section("Calibration recording") {
            Picker("Purpose", selection: $model.instrument) {
                Text("Personal gaze").tag(false)
                Text("Instrument check").tag(true)
            }.pickerStyle(.segmented).onChange(of: model.instrument) { model.reset() }
            Text(
                model.instrument
                    ? "Use a dedicated fine evaluator session."
                    : "Use Head movement for small turns and shifts. Follow the targets in each of the five head positions. Keep your head still for Grid or Pilot."
            )
            if fits.isEmpty {
                Text("No suitable recording. Choose a data folder or prepare a new session.").foregroundStyle(
                    .secondary)
            } else {
                Picker("Fit", selection: $model.fitURL) {
                    Text("Select a recording").tag(URL?.none)
                    ForEach(fits) { row in Text(label(row)).tag(Optional(row.id)) }
                }.onChange(of: model.fitURL) { model.problem = nil }
            }
            HStack {
                if !model.instrument {
                    Button("Prepare head movement…") { record(evaluation: false, motion: true) }
                }
                Button(model.instrument ? "Prepare recording…" : "Prepare grid…") { record(evaluation: false) }
                Button("Use saved profile…") { if let fit { openProfile(fit) } }.disabled(fit == nil)
            }
        }
    }

    private func summary(_ saved: GazeCalibration.Saved) -> some View {
        Section("Frozen profile · \(saved.info.day)") {
            Text("Fit coverage only. Check accuracy on a different day.").foregroundStyle(.secondary)
            Text("Eligible frames · \(saved.info.coverage.frames) across \(saved.info.coverage.eligible) fixations")
            LabeledContent("Head motion", value: saved.info.head == nil ? "Fixed head" : "Compensated")
            counts("Right eye", saved.info.right)
            counts("Left eye", saved.info.left)
            if !saved.info.instrument {
                if !model.adaptive.isEmpty {
                    GazeSetupSummary(entries: model.adaptive)
                    Text("Evaluation uses the selected profile only. Automatic matching applies to live tracking.")
                }
                Button("Open Live Camera") {
                    model.presented = false
                    workspace.destination = .live
                }.disabled(model.busy)
            }
            Button("Show profile in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.url]) }
        }
    }

    private func counts(_ name: String, _ eye: GazeProfile.Eye) -> some View {
        LabeledContent(name, value: "\(eye.frames) frames · \(eye.fixations) fixations · \(eye.positions) positions")
    }

    private func evaluation(_ fit: LibrarySession) -> some View {
        let choices = library.rows.filter { $0.canEvaluate(fit) }
        return Section("Independent evaluation") {
            Text("Select evaluator sessions from another day with the same camera and setup. The profile stays fixed.")
            if choices.isEmpty {
                Text("No matching evaluator session. Keep this profile and return after recording on a different day.")
                    .foregroundStyle(.secondary)
            }
            ForEach(choices) { row in
                Toggle(
                    label(row),
                    isOn: Binding(
                        get: { model.held.contains(row.id) },
                        set: { enabled in
                            if enabled { model.held.insert(row.id) } else { model.held.remove(row.id) }
                        })
                ).toggleStyle(.checkbox)
            }
            Button(fit.scenario == "head" ? "Prepare head movement check…" : "Prepare evaluator grid…") {
                record(evaluation: true, motion: fit.scenario == "head")
            }
            .disabled(GuidedCatalog.today == fit.day)
            if GuidedCatalog.today == fit.day {
                Text("Record the evaluator session after \(fit.day).").foregroundStyle(.secondary)
            }
        }
    }

    private var geometry: some View {
        Section("Measurements") {
            if !model.instrument {
                GazeSmoothingPicker(mode: $model.smoothing)
                Text("Detect fixations and saccades before smoothing. Compare the selected filter on the same frames.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Estimate direction in degrees", isOn: $model.geometry.enabled)
            if model.geometry.enabled {
                Text(
                    "Use millimeters. Measure perpendicular distance to the display. X and Y are offsets from its center, positive to the right and down."
                )
                ForEach(GazeGeometry.names.indices, id: \.self) { i in
                    TextField(GazeGeometry.names[i], text: $model.geometry.fields[i], prompt: Text("mm"))
                }
                if model.geometry.arguments == nil {
                    Text("Enter six measurements. Only X and Y can be zero or negative.").foregroundStyle(.orange)
                }
            } else {
                Text("Screen error only, in pixels.").foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = model.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled).lineLimit(4)
            }
            if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.saved == nil ? "Measuring both eyes and fitting maps…" : "Checking held-out sessions…")
                    Spacer()
                    Button(model.cancelling ? "Stopping…" : "Cancel", action: model.cancel).disabled(model.cancelling)
                }
            } else {
                HStack {
                    if model.saved != nil { Button("Start over", action: model.reset) }
                    Text("New files stay in data/").foregroundStyle(.secondary)
                    Spacer()
                    Button(model.saved == nil ? "Fit and save profile" : "Evaluate and open report", action: run)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(
                            fit == nil || model.training == nil || library.loading || library.problem != nil
                                || (model.saved != nil && (model.held.isEmpty || model.geometry.arguments == nil)))
                }
            }
        }.padding()
    }

    private func label(_ row: LibrarySession) -> String {
        "\(row.started) · \(row.scenario) · \(row.gazeSetup) · \(row.camera.prefix(8)) · \(row.id.lastPathComponent)"
    }

    private func run() {
        guard let root = library.root, let fit else { return }
        model.start(root: root, fit: fit, rows: library.rows) { report in
            workspace.accuracy = report
            model.presented = false
        }
    }

    private func chooseTraining() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = AppText.text(
            "Choose the trusted Eyelevel Training folder. Calibration runs Python code from this folder.")
        if panel.runModal() == .OK { model.training = panel.url }
    }

    private func openProfile(_ fit: LibrarySession) {
        let panel = NSOpenPanel()
        panel.directoryURL = library.root
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { model.restore(url, fit: fit) }
    }

    private func record(evaluation: Bool, motion: Bool = false) {
        guard workspace.allowNewPlan() else { return }
        workspace.wizard.newSession()
        workspace.wizard.setup.root = library.root
        if evaluation { workspace.wizard.evaluationSetup = fit }
        workspace.plan = SessionPlan(
            name: motion ? .head : (model.instrument && !evaluation ? .fine : .grid),
            split: evaluation || model.instrument ? "evaluator" : "train")
        model.presented = false
        workspace.destination = .record
    }
}
