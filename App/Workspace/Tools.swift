import SwiftUI

struct RecordPlan: View {
    @Bindable var workspace: Workspace
    let model: AppModel

    var body: some View {
        Form {
            CollectionLauncher(workspace: workspace, model: model)
            options
            if !workspace.wizard.hasConfiguration, let next = workspace.recommendation,
                next.scenario == workspace.plan.name
            {
                Section("Report recommendation") {
                    if let camera = next.camera { LabeledContent("Camera key", value: camera).textSelection(.enabled) }
                    if let light = next.lighting { LabeledContent("Lighting", value: light) }
                }
            }
            if workspace.wizard.hasConfiguration {
                draftSummary
            } else {
                budget
            }
        }.formStyle(.grouped)
        HStack {
            if workspace.wizard.hasDraft {
                Button("Discard draft…") {
                    if workspace.allowNewPlan(discard: true) { workspace.wizard.newSession(resetPlan: true) }
                }
            }
            Spacer()
            Button("Continue to camera setup") {
                continueSetup()
            }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(
                workspace.rehearsing)
        }.padding()
    }

    private func continueSetup() {
        let wizard = workspace.wizard
        let fit = workspace.plan.split == "evaluator" ? wizard.evaluationSetup : nil
        let next = fit == nil ? workspace.recommendation : nil
        let camera = model.cameras.first { CameraModeKey.key($0.id) == (fit?.camera ?? next?.camera) }
        let restore = !wizard.hasConfiguration
        wizard.continueSetup(cameraID: camera?.id ?? (fit == nil ? model.cameraID : ""), next: next)
        if restore, wizard.setup.root == nil { wizard.setup.root = workspace.library.root }
        guard restore, camera != nil else { return }
        if let fit {
            wizard.setup.position = fit.position ?? ""
            wizard.setup.placement = fit.placement
            wizard.setup.distance = fit.distanceMM.map { String($0) } ?? ""
        } else if next?.scenario == workspace.plan.name, let key = next?.setup,
            let config = workspace.report?.setups.first(where: { $0.setup == key })?.configuration
        {
            wizard.restoreCoverage(config)
        }
    }

    private var draftSummary: some View {
        let setup = workspace.wizard.setup
        let extra =
            (setup.recordScreen ? [AppText.text("Main display")] : []) + setup.sources.map { AppText.text($0.title) }
        return Section("Current setup") {
            if let placement = setup.placement { PlacementSummary(placement: placement) }
            LabeledContent(
                "Camera",
                value: model.cameras.first { $0.id == setup.cameraID }?.name ?? AppText.text("Select a camera"))
            LabeledContent(
                "Additional sources", value: extra.isEmpty ? AppText.text("None") : extra.joined(separator: " · "))
            LabeledContent("Time limit", value: AppText.format("%@ seconds", setup.seconds))
            if !setup.validDuration {
                Text("Adjust the time limit in camera setup. Suggested limit: \(setup.suggestedSeconds) seconds.")
            }
            if let bytes = setup.bytes {
                LabeledContent(
                    "Storage including reserve",
                    value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            }
        }
    }

    private var budget: some View {
        Section("Time budget") {
            LabeledContent("Suggested limit", value: AppText.format("%lld seconds", workspace.plan.suggestedSeconds))
            LabeledContent(
                "HD storage including reserve",
                value: ByteCountFormatter.string(
                    fromByteCount: RecordingSpace.required(
                        size: .hd, seconds: Double(workspace.plan.suggestedSeconds)), countStyle: .file))
        }
    }

    @ViewBuilder private var options: some View {
        Section("Single-camera session") {
            if workspace.wizard.setup.collectionID != nil {
                Text("Collection · \(workspace.plan.name.title) · \(AppText.text(workspace.plan.split))")
                Text("Discard this draft to change the scenario. Saved progress stays in the library.")
            } else if let steps = workspace.plan.sourceSteps {
                LabeledContent(
                    "Repeat",
                    value: AppText.format(
                        "%lld selected steps · %@ · %@", steps.count, workspace.plan.name.title,
                        AppText.text(workspace.plan.split)))
                Button("Use full scenario") { workspace.plan.sourceSteps = nil }
            } else {
                scenarioOptions
            }
            if let plan = workspace.plan.scenario {
                LabeledContent("Steps", value: String(plan.steps.count))
                Text(AppText.text(plan.steps[0].task.instruction))
                Button(workspace.rehearsing ? "Rehearsing…" : "Rehearse without camera", action: workspace.rehearse)
                    .disabled(workspace.rehearsing)
            }
        }
    }

    @ViewBuilder private var scenarioOptions: some View {
        Picker(
            "Scenario",
            selection: Binding(
                get: { workspace.plan.name },
                set: { name in
                    workspace.plan.name = name
                    if !name.splits.contains(workspace.plan.split) { workspace.plan.split = name.splits[0] }
                })
        ) {
            ForEach(RecordingScenario.Name.allCases, id: \.self) { Text($0.title) }
        }
        Picker("Split", selection: $workspace.plan.split) {
            ForEach(workspace.plan.name.splits, id: \.self) { Text(AppText.text($0.capitalized)).tag($0) }
        }
        Stepper("Rounds  \(workspace.plan.rounds)", value: $workspace.plan.rounds, in: 1...10)
        TextField("Seed", value: $workspace.plan.seed, format: .number.grouping(.never))
    }
}

struct CommandText: View {
    let value: String
    var body: some View {
        Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        Button("Copy command", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
    }
}

struct AnalysisTools: View {
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Local playback") {
                Text("Open a movie or a recording stream in a separate window. Playback does not use the camera.")
                if let url = workspace.player.url { LabeledContent("Open file", value: url.lastPathComponent) }
                Button("Open Local Player") { openWindow(id: "player") }.buttonStyle(.borderedProminent)
            }
            if workspace.destination == .detectors {
                Section("Inspect in Local Player") {
                    ForEach(
                        [
                            PlayerMode.detectors, .tracking, .irises, .blinks, .reliability, .geometryQuality, .eyes,
                            .face,
                        ],
                        id: \.self
                    ) { mode in
                        Button {
                            workspace.player.select(mode)
                            openWindow(id: "player")
                        } label: {
                            HStack {
                                Text(LocalizedStringKey(mode.rawValue))
                                Spacer()
                                Image(systemName: "arrow.up.forward.square")
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.disabled(workspace.player.scanProgress != nil)
            } else {
                Button("Choose a detector…") { workspace.destination = .detectors }
            }
        }.formStyle(.grouped)
    }
}
