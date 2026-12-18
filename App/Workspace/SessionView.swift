import SwiftUI

struct SessionView: View {
    let folder: URL
    let workspace: Workspace
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var detail: SessionDetail?
    @State private var problem: String?
    @State private var showingReport = false
    @State private var verifying = false
    @State private var verification: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Sessions", systemImage: "chevron.left") { workspace.library.selection = nil }
                    .keyboardShortcut("[", modifiers: .command)
                Spacer()
                if detail?.report != nil && problem == nil && !verifying {
                    Picker("View", selection: $showingReport) {
                        Text("Details").tag(false)
                        Text("Recording report").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Button("Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }.padding()
            Divider()
            if let detail {
                if showingReport, let report = detail.report {
                    RecordingSummary(report: report, saved: true, stream: detail.stream)
                } else {
                    information(detail)
                }
                Divider()
                actions(detail)
            } else if let problem {
                ContentUnavailableView(
                    "Session unavailable", systemImage: "exclamationmark.triangle",
                    description: Text(folder.lastPathComponent + "\n" + problem))
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }.task {
            do {
                detail = try await Task.detached { try SessionDetail.load(folder) }.value
                problem = workspace.library.rows.first { $0.id == folder }?.verificationFailure
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func information(_ item: SessionDetail) -> some View {
        let meta = item.metadata
        return Form {
            Section {
                LibraryRow(row: workspace.library.rows.first { $0.id == folder } ?? item.row)
                if let issue = item.issue { Text(issue).foregroundStyle(.orange) }
                LabeledContent("Session", value: meta.sessionID.uuidString)
                LabeledContent(
                    "Frame data", value: ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                if let left = item.metadata.remainingSeconds { LabeledContent("Paused", value: "\(left) seconds left") }
                if let plan = item.plan {
                    LabeledContent(
                        "Plan", value: "\(plan.steps.count) steps · seed \(plan.seed) · \(plan.rounds) rounds")
                }
                if problem == nil, let report = item.report {
                    LabeledContent("Duration", value: String(format: "%.2f s", report.duration))
                    LabeledContent("Eligible frames", value: String(report.eligibleFrames))
                }
            }
            Section("Check current files") {
                Text("The recording report is a snapshot. Verify reads all frames and checks the target log.")
                if verifying { ProgressView("Verifying…") }
                if let verification { Text(verification) }
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
            camera(meta)
        }.formStyle(.grouped).textSelection(.enabled)
    }

    private func camera(_ meta: CameraMetadata) -> some View {
        Section("Capture conditions") {
            LabeledContent("Camera key", value: meta.mode.cameraKey).lineLimit(1).truncationMode(.middle)
            LabeledContent("Format", value: "\(meta.mode.width) × \(meta.mode.height) · \(meta.mode.configuration)")
            LabeledContent("Rate", value: meta.presentationFPS.map { String(format: "%.2f fps", $0) } ?? "Not measured")
            if let placement = meta.placement { PlacementSummary(placement: placement) }
            LabeledContent("Camera position", value: meta.position ?? "Unknown")
            LabeledContent("Lighting", value: meta.lighting ?? "Unknown")
            LabeledContent("Distance", value: meta.distanceMM.map { "\($0) mm" } ?? "Unknown")
            LabeledContent("Lens profile", value: meta.profile == nil ? "Absent" : "Included")
            LabeledContent("Screen geometry", value: meta.screenCornersMM == nil ? "Absent" : "Included")
        }
    }

    private func actions(_ item: SessionDetail) -> some View {
        HStack {
            Button("Open video", systemImage: "play") {
                workspace.player.select(.source)
                workspace.player.open(item.stream)
                openWindow(id: "player")
            }.disabled(workspace.player.scanProgress != nil || verifying || problem != nil)
            Button(verifying ? "Cancel check" : "Verify") {
                verifying.toggle()
                showingReport = false
            }.task(id: verifying) {
                if verifying { await verify(item) }
            }
            Spacer()
            if let plan = item.plan {
                Button("Repeat plan") { repeatPlan(plan, item: item, steps: plan.sourceSteps) }
                    .disabled(workspace.wizard.busy || verifying)
                if problem == nil, let missed = item.report?.missing, !missed.isEmpty {
                    Button(item.metadata.remainingSeconds == nil ? "Repeat missing" : "Resume capture…") {
                        repeatPlan(plan, item: item, steps: missed)
                    }
                    .buttonStyle(.borderedProminent).disabled(workspace.wizard.busy || verifying)
                }
            }
        }.padding()
    }

    private func verify(_ item: SessionDetail) async {
        verification = nil
        let work = Task.detached(priority: .utility) { try item.verify() }
        let result = await withTaskCancellationHandler {
            await work.result
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let checked):
            problem = nil
            detail = checked.detail
            verification = checked.message
            workspace.library.recordCheck(checked.detail, failure: nil)
        case .failure(let error):
            let message = "Verification failed. " + error.localizedDescription
            problem = message
            workspace.library.recordCheck(item, failure: message)
        }
        verifying = false
    }

    private func repeatPlan(_ plan: RecordingScenario, item: SessionDetail, steps: [Int]?) {
        let wizard = workspace.wizard
        guard workspace.allowNewPlan() else { return }
        let selection = SessionPlan(
            name: plan.name, split: plan.split, seed: plan.seed, rounds: plan.rounds, sourceSteps: steps)
        let camera = model.cameras.first { CameraModeKey.key($0.id) == item.metadata.mode.cameraKey }
        wizard.configure(selection, cameraID: camera?.id ?? "", next: nil)
        wizard.setup.root = workspace.library.root
        if steps != nil, steps == item.report?.missing {
            wizard.setup.customSeconds = item.metadata.remainingSeconds.map { String($0) }
        }
        wizard.setup.position = item.metadata.position ?? ""
        wizard.setup.placement = camera == nil ? nil : item.metadata.placement
        wizard.setup.collectionID = camera == nil ? nil : item.metadata.collectionID
        wizard.setup.lighting = item.metadata.lighting ?? ""
        wizard.setup.distance = item.metadata.distanceMM.map { String($0) } ?? ""
        wizard.problem =
            "Check the camera, format and conditions. Select the lens profile and screen geometry again if needed."
        workspace.destination = .record
    }
}
