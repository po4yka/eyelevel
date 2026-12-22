import SwiftUI

struct RecordingResultView: View {
    let report: RecordingReport
    let folder: URL
    let workspace: Workspace
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RecordingSummary(
            report: report, saved: workspace.wizard.saved, stream: folder.appendingPathComponent(report.stream))
        if workspace.wizard.saved && report.usable && supportsCalibration {
            Button("Continue to gaze calibration…") {
                workspace.calibration.resume(report, folder: folder)
                workspace.destination = .accuracy
            }.padding(.bottom, 8)
        }
        Divider()
        RestPanel(workspace: workspace, model: model, report: report)
        actions
    }

    private var supportsCalibration: Bool {
        let plan = report.scenario
        if plan.split == "train" { return [.grid, .pilot, .head].contains(plan.name) }
        guard plan.split == "evaluator" else { return false }
        if let saved = workspace.calibration.saved {
            return saved.info.camera == report.cameraKey && !report.started.hasPrefix(saved.info.day)
        }
        return plan.name == .fine
    }

    private var actions: some View {
        HStack {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(RecordingReport.filename)]
                )
            }.labelStyle(.iconOnly).help("Show in Finder")
            Button("Review recording") {
                workspace.player.select(.source)
                workspace.player.open(folder.appendingPathComponent(report.stream))
                openWindow(id: "player")
            }.disabled(!report.intact || workspace.player.scanProgress != nil)
            Spacer()
            Button("New session") { workspace.wizard.newSession() }
            if !report.missing.isEmpty {
                Button(
                    report.remainingSeconds != nil && workspace.wizard.saved
                        ? "Resume capture…" : report.usable ? "Repeat missing" : "Repeat session",
                    action: workspace.wizard.repeatMissing
                )
                .disabled(workspace.wizard.eyesTired)
                .buttonStyle(.borderedProminent)
            }
        }.padding()
    }
}

struct RecordingSummary: View {
    let report: RecordingReport
    let saved: Bool
    let stream: URL

    var body: some View {
        Form {
            Section {
                Label(
                    AppText.text(title), systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.title2.bold()).foregroundStyle(ready ? Color.primary : .orange)
                Text("\(report.scenario.name.title) · \(AppText.text(report.scenario.split)) · \(report.started)")
                ProgressView(
                    value: Double(report.visits.count - report.missing.count), total: Double(report.visits.count)
                ) {
                    Text("\(report.visits.count - report.missing.count) of \(report.visits.count) steps usable")
                }
                LabeledContent("Duration · frame timestamps", value: AppText.format("%.2f s", report.duration))
                LabeledContent(
                    "Frame integrity",
                    value: report.intact ? AppText.text("Passed") : AppText.format("%lld failed", report.failed))
                LabeledContent("Continuous capture", value: AppText.text(report.continuous ? "Passed" : "Failed"))
                if !report.usable { Text("Capture failed verification. Repeat all steps in this session.") }
            }
            ReportExport(label: "Export recording report…") { ReportBook.recording(report) }
            if saved && report.usable && report.scenario.split != "test" {
                LightingReview(report: report, stream: stream)
                ConditionReview(report: report, stream: stream)
            }
            outcomes
            capture
            details
        }.formStyle(.grouped).monospacedDigit()
    }

    private var ready: Bool { saved && report.missing.isEmpty }
    private var title: String {
        if !report.usable { return "Recording failed verification" }
        if !saved { return "Catalog unavailable" }
        if report.missing.count == 1 { return "1 step to repeat" }
        return ready ? "Session complete" : AppText.format("%lld steps to repeat", report.missing.count)
    }

    private var outcomes: some View {
        let count = report.scenario.steps.count { $0.task == .fixate }
        return Section("Task coverage") {
            if count > 0 {
                LabeledContent("Correct answers", value: "\(report.correct) / \(count)")
                LabeledContent("Usable fixations", value: "\(report.fixations) / \(count)")
            }
            if count < report.visits.count {
                let timed = report.usable ? report.visits.count { $0.outcome == .completed } : 0
                LabeledContent("Usable timed steps", value: "\(timed) / \(report.visits.count - count)")
            }
            LabeledContent("Eligible frames", value: String(report.eligibleFrames))
            Text("Coverage describes recorded intervals. It cannot confirm actual gaze or pose.").foregroundStyle(
                .secondary)
        }
    }

    private var capture: some View {
        DisclosureGroup("Capture and display timing") {
            LabeledContent("Frames", value: String(report.frames))
            if report.duration > 0 {
                LabeledContent(
                    "Presentation rate", value: AppText.format("%.2f fps", Double(report.frames - 1) / report.duration))
            }
            LabeledContent("Dropped frames", value: String(report.dropped))
            LabeledContent("Irregular intervals", value: String(report.gaps))
            LabeledContent("Longest interval", value: AppText.format("%.2f ms", report.longestInterval * 1000))
            LabeledContent("Format or effect changes", value: String(report.changes))
            LabeledContent(
                "Request to display · p95",
                value: report.presentationP95MS.map { AppText.format("%.2f ms", $0) } ?? AppText.text("Not measured"))
        }
    }

    private var details: some View {
        Section("Steps in the original plan") {
            ForEach(report.visits.indices, id: \.self) { i in
                let visit = report.visits[i]
                if !report.usable || !visit.outcome.accepted { row(i) }
            }
            if report.usable && report.missing.count < report.visits.count {
                DisclosureGroup("Accepted steps") {
                    ForEach(report.visits.indices, id: \.self) { i in
                        if report.visits[i].outcome.accepted { row(i) }
                    }
                }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let step = report.scenario.steps[i]
        let visit = report.visits[i]
        let position =
            step.task.showsTarget
            ? String(format: " · x %.1f%%  y %.1f%%", step.target.x * 100, step.target.y * 100) : ""
        return VStack(alignment: .leading, spacing: 4) {
            Text(
                "#\(visit.sourceIndex + 1) · \(AppText.text(step.task == .free ? "Free gaze" : step.task.rawValue.capitalized)) · \(AppText.text(step.pose.rawValue))\(position)"
            )
            .bold()
            Text(
                "\(AppText.text(visit.outcome.label)) · \(visit.frames) frames · \(report.usable ? visit.eligible : 0) eligible"
            )
            .foregroundStyle(.secondary)
        }
    }

}

extension RecordingReport.Outcome {
    var label: String {
        switch self {
        case .correct: "Correct"
        case .completed: "Completed"
        case .wrong: "Wrong answer"
        case .timeout: "No answer in time"
        case .interrupted: "Window lost focus"
        case .ended: "Stopped early"
        case .missing: "Not shown"
        case .tooShort: "No eligible frames"
        case .truncated: "Incomplete timed interval"
        }
    }
}
