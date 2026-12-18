import SwiftUI

struct RecordPlan: View {
    @Bindable var workspace: Workspace
    let model: AppModel

    var body: some View {
        Form {
            options
            if let next = workspace.report?.next, next.scenario == workspace.plan.name {
                Section("Report recommendation") {
                    if let camera = next.camera { LabeledContent("Camera key", value: camera).textSelection(.enabled) }
                    if let light = next.lighting { LabeledContent("Lighting", value: light) }
                    if !next.canRecordToday { Text("Use a different day from the report date.") }
                }
            }
            Section("Time budget") {
                LabeledContent("Suggested limit", value: "\(workspace.plan.suggestedSeconds) seconds")
                LabeledContent(
                    "HD storage including reserve",
                    value: ByteCountFormatter.string(
                        fromByteCount: RecordingSpace.required(
                            size: .hd, seconds: Double(workspace.plan.suggestedSeconds)), countStyle: .file))
            }
        }.formStyle(.grouped)
        HStack {
            Spacer()
            Button("Continue to camera setup") {
                let next = workspace.report?.next
                let camera = model.cameras.first { CameraModeKey.key($0.id) == next?.camera }
                workspace.wizard.configure(workspace.plan, cameraID: camera?.id ?? model.cameraID, next: next)
            }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(
                workspace.rehearsing)
        }.padding()
    }

    @ViewBuilder private var options: some View {
        Section("Single-camera session") {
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
                ForEach(workspace.plan.name.splits, id: \.self) { Text($0.capitalized) }
            }
            Stepper("Rounds  \(workspace.plan.rounds)", value: $workspace.plan.rounds, in: 1...10)
            TextField("Seed", value: $workspace.plan.seed, format: .number.grouping(.never))
            if let plan = workspace.plan.scenario {
                LabeledContent("Steps", value: String(plan.steps.count))
                Text(plan.steps[0].task.instruction)
                Button(workspace.rehearsing ? "Rehearsing…" : "Rehearse without camera", action: workspace.rehearse)
                    .disabled(workspace.rehearsing)
            }
        }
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
                                Text(mode.rawValue)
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
