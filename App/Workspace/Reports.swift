import SwiftUI

struct SessionRows: View {
    let report: SessionReport
    var limit: Int = .max

    var body: some View {
        let sessions = report.sessions.sorted { $0.day > $1.day }.prefix(limit)
        ForEach(Array(sessions.enumerated()), id: \.offset) { _, item in
            HStack {
                VStack(alignment: .leading) {
                    Text(item.scenario.capitalized).bold()
                    Text("\(item.day) · \(item.split)").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(item.frames) frames").monospacedDigit()
                if !item.excluded.isEmpty {
                    Label(item.excluded.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                }
            }.help(item.session)
        }
    }
}

struct Reports: View {
    let workspace: Workspace
    let model: AppModel

    var body: some View {
        @Bindable var model = workspace.calibration
        Form {
            if workspace.destination == .accuracy {
                HStack {
                    Button("Calibrate gaze…", systemImage: "scope") { model.presented = true }
                        .buttonStyle(.borderedProminent).disabled(workspace.reading || workspace.wizard.busy)
                    if let url = model.reportURL {
                        Button("Show saved report") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }
            HStack {
                Button(workspace.reading ? "Reading…" : "Open report…", action: workspace.loadReport)
                    .disabled(workspace.reading)
                if let report = workspace.accuracy, workspace.destination == .accuracy {
                    Text(report.instrument ? "Instrument check" : "Held-out gaze").bold()
                    Spacer()
                    let metric: AccuracyReport.Metric = report.geometryMm == nil ? .screen : .direction
                    let value = report.pooled.value(.binocular, metric, p95: false)
                    Text("Paired median · " + metric.format(value)).monospacedDigit()
                } else {
                    Text("Reports stay in memory until you quit. Open a new report after recording.").foregroundStyle(
                        .secondary)
                }
            }
            if workspace.destination == .accuracy {
                accuracy
            } else {
                instructions
            }
        }.formStyle(.grouped)
            .sheet(isPresented: $model.presented) { GazeWizardView(workspace: workspace, model: model) }
    }

    @ViewBuilder private var accuracy: some View {
        if let report = workspace.accuracy {
            AccuracyView(report: report) { choice in
                guard let camera = self.model.cameras.first(where: { CameraModeKey.key($0.id) == report.camera }) else {
                    workspace.failure = AppText.text("Connect the camera used for calibration.")
                    return
                }
                guard workspace.allowNewPlan() else { return }
                workspace.wizard.prepareRecommendation(choice, cameraID: camera.id, root: workspace.library.root)
                workspace.destination = .record
            }.id(report.id)
        } else {
            Section("Independent evaluation") {
                Text(
                    "Inspect screen error, direction and missing measurements by target, eye and head pose. Supply measured geometry with --geometry-mm WIDTH HEIGHT DISTANCE X Y IPD for degrees."
                )
                Text(
                    "Open the JSON output of tracker_eval gaze. For a new report, set FIT and HELD to catalogs from different days and run in Training."
                )
                CommandText(
                    value:
                        "uv run --locked python -m eyelevel_data.tracker_eval gaze \"$FIT\" \"$HELD\" --output ../data/accuracy.json"
                )
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        Section("Create a coverage report") {
            Text(
                "Run this command in Training. Use a new file name for each report. Open the JSON file here to inspect its sessions and coverage."
            )
            CommandText(
                value: "uv run --locked python -m eyelevel_data.coverage --output ../data/coverage.json")
        }
    }
}
