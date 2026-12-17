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

    var body: some View {
        Form {
            Section {
                Button(workspace.reading ? "Reading…" : "Open report…", action: workspace.loadReport)
                    .disabled(workspace.reading)
                Text("Reports stay in memory until you quit. Open a new report after recording.").foregroundStyle(
                    .secondary)
            }
            if workspace.destination == .accuracy {
                accuracy
            } else if let report = workspace.report {
                if workspace.destination == .coverage {
                    Section("Coverage on \(report.day)") {
                        ProgressView(value: Double(report.coveredCells), total: Double(report.requiredCells)) {
                            Text("\(report.coveredCells) of \(report.requiredCells) conditions met")
                        }
                        if let next = report.next {
                            Button("Prepare \(next.scenario.title)", action: workspace.prepare)
                        }
                        Button("View sessions") { workspace.destination = .sessions }
                    }
                }
                Section("Sessions in report · \(report.sessions.count)") {
                    if report.sessions.isEmpty { Text("No sessions in this report.") }
                    SessionRows(report: report)
                }
            } else {
                instructions
            }
        }.formStyle(.grouped)
    }

    @ViewBuilder private var accuracy: some View {
        if let report = workspace.accuracy {
            Section(report.instrument ? "Instrument check" : "Held-out gaze") {
                LabeledContent("Eligible frames", value: String(report.pooled.eligibleFrames))
                scores("Both eyes", report.pooled.binocular)
                scores("Right eye", report.pooled.right)
                scores("Left eye", report.pooled.left)
            }
        } else {
            Section("Independent evaluation") {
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

    private func scores(_ title: String, _ score: AccuracyReport.Result) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title, value: "\(score.frames) frames").bold()
            LabeledContent("Screen error · median / p95", value: format(score.screenPx, unit: "px"))
            LabeledContent("Direction error · median / p95", value: format(score.directionDeg, unit: "°"))
        }.monospacedDigit()
    }

    private func format(_ stats: AccuracyReport.Stats?, unit: String) -> String {
        guard let stats else { return "Not measured" }
        return String(format: "%.2f / %.2f %@", stats.median, stats.p95, unit)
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
