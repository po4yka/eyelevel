import SwiftUI

extension SessionLibrary {
    var todaySplit: String? {
        rows.first { $0.status != .invalid && $0.started.hasPrefix(GuidedCatalog.today + "T") }?.split
    }

    var nextTask: CollectionTask? {
        guard !loading, problem == nil, programError == nil else { return nil }
        return CollectionProgram.next(in: tasks, split: todaySplit)
    }
}

struct CollectionLauncher: View {
    let workspace: Workspace
    let model: AppModel
    @State private var presented = false

    var body: some View {
        Section("Recording program") {
            if let next = workspace.library.nextTask {
                TaskButton(
                    workspace: workspace, model: model, item: next,
                    label: "Continue program · \(next.name.title) · \(next.profile.label)")
            } else if !workspace.library.tasks.isEmpty && !workspace.library.loading {
                Text(
                    workspace.library.tasks.allSatisfy { $0.remaining.isEmpty }
                        ? "Program complete" : "Review the folder and today's split before continuing.")
            }
            Button("Program and coverage…") { presented = true }
                .sheet(isPresented: $presented) { CollectionView(workspace: workspace, model: model) }
        }
    }
}

private struct TaskButton: View {
    let workspace: Workspace
    let model: AppModel
    let item: CollectionTask
    let label: String
    var opened: () -> Void = {}

    var body: some View {
        let library = workspace.library
        let choice = model.cameras.first { CameraModeKey.key($0.id) == item.profile.camera }
        if let choice, let root = library.root {
            if let split = library.todaySplit, split != item.profile.split {
                Text("Another day · today is \(split)").foregroundStyle(.secondary)
            } else {
                Button(label) {
                    guard workspace.allowNewPlan() else { return }
                    workspace.wizard.prepareCollection(
                        item, root: root, cameraID: choice.id,
                        minutes: library.program.breakMinutes)
                    workspace.destination = .record
                    opened()
                }.disabled(workspace.rehearsing || library.loading || library.problem != nil)
            }
        } else {
            Text("Connect the selected camera").foregroundStyle(.secondary)
        }
    }
}

struct CollectionView: View {
    let workspace: Workspace
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var profile = CollectionProfile()
    @State private var adding = false
    @State private var failure: String?
    @State private var removal: CollectionProfile?
    private var library: SessionLibrary { workspace.library }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Recording program").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            Form {
                Section {
                    Button(library.root?.path ?? "Choose data folder…", action: library.choose)
                    if let root = library.root { Button("Refresh") { library.refresh(root) } }
                    if let problem = failure ?? library.problem ?? library.programError {
                        Text(problem).foregroundStyle(.red)
                    }
                }
                if library.loading {
                    ProgressView("Checking local sessions…")
                } else if library.root != nil && library.programError == nil && library.problem == nil {
                    settings
                    if adding { editor }
                    matrix
                } else {
                    Text("Choose a local folder named data. Each program stays with its recordings.")
                }
            }.formStyle(.grouped)
        }.frame(minWidth: 650, idealWidth: 760, minHeight: 460, idealHeight: 600)
            .onAppear { selectCamera() }
            .confirmationDialog(
                "Remove this profile from the program? Recordings stay on disk.",
                isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                presenting: removal
            ) { item in
                Button("Remove profile", role: .destructive) {
                    save { program in program.profiles.removeAll { $0.id == item.id } }
                }
            }
    }

    private func selectCamera() {
        if let camera = model.cameras.first(where: { $0.id == model.cameraID }) ?? model.cameras.first {
            profile.camera = CameraModeKey.key(camera.id)
        }
    }

    private var settings: some View {
        Section("Collection settings") {
            Picker("Camera for new profiles", selection: $profile.camera) {
                Text("Choose camera").tag("")
                ForEach(model.cameras) { Text($0.name).tag(CameraModeKey.key($0.id)) }
            }
            Stepper(
                "Rest reminder and capture pause · \(library.program.breakMinutes) min",
                value: Binding(
                    get: { library.program.breakMinutes },
                    set: { value in
                        save { $0.breakMinutes = value }
                    }), in: 1...60)
            if library.program.profiles.isEmpty {
                Button("Add starter program · 8 profiles × 4 scenarios") {
                    save { $0.profiles = CollectionProfile.starter(camera: profile.camera) }
                }.disabled(profile.camera.isEmpty)
                Text(
                    "Day, evening, lamp, side light, diffuse and dim light. Check the distance and placement before each recording."
                )
            }
            Button(adding ? "Close profile editor" : "Add custom profile…") { adding.toggle() }
        }
    }

    private var editor: some View {
        Section("New conditions") {
            TextField("Lighting", text: $profile.lighting)
            TextField("Camera position", text: $profile.position)
            Stepper("Eye to screen · \(profile.distance) mm", value: $profile.distance, in: 100...5000, step: 10)
            Picker("Split", selection: $profile.split) {
                ForEach(["train", "validation", "test", "evaluator"], id: \.self) { Text($0) }
            }.onChange(of: profile.split) {
                profile.scenarios = profile.scenarios.filter { $0.splits.contains(profile.split) }
            }
            TextField("Seed", value: $profile.seed, format: .number.grouping(.never))
            ForEach(RecordingScenario.Name.allCases.filter { $0.splits.contains(profile.split) }, id: \.self) { name in
                Toggle(
                    name.title,
                    isOn: Binding(
                        get: { profile.scenarios.contains(name) },
                        set: { selected in
                            profile.scenarios.removeAll { $0 == name }
                            if selected { profile.scenarios.append(name) }
                        }))
            }
            Button("Save profile") {
                if save({ $0.profiles.append(profile) }) {
                    profile.id = UUID()
                    adding = false
                }
            }.disabled(!profile.valid)
        }
    }

    @ViewBuilder private var matrix: some View {
        if !library.tasks.isEmpty {
            let done = library.tasks.count(where: { $0.remaining.isEmpty })
            Section("Coverage · \(done) of \(library.tasks.count) scenarios complete") {
                ProgressView(value: Double(done), total: Double(library.tasks.count))
                Text("Counts show accepted steps by requested pose. Review measured angles separately.")
                if let task = library.nextTask {
                    TaskButton(
                        workspace: workspace, model: model, item: task,
                        label: "Next · \(task.name.title) · \(task.profile.label)"
                    ) { dismiss() }
                }
            }
            Section("Condition matrix") {
                ProgramGrid(tasks: library.tasks, profiles: library.program.profiles)
            }
            ForEach(library.program.profiles) { conditions in
                Section(conditions.label) {
                    let camera = model.cameras.first { CameraModeKey.key($0.id) == conditions.camera }
                    HStack {
                        Text(
                            "\(camera?.name ?? String(conditions.camera.prefix(10))) · \(conditions.split) · Seed \(conditions.seed)"
                        )
                        Spacer()
                        Button("Remove…") { removal = conditions }
                    }
                    ForEach(library.tasks.filter { $0.profile.id == conditions.id }) { task in
                        row(task)
                    }
                }
            }
        }
    }

    private func row(_ task: CollectionTask) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(task.name.title).bold()
                Text("\(task.completed)/\(task.steps.count)")
                Spacer()
                if task.remaining.isEmpty {
                    Label("Complete", systemImage: "checkmark.circle")
                } else {
                    TaskButton(
                        workspace: workspace, model: model, item: task,
                        label: task.completed == 0 ? "Prepare" : "Continue"
                    ) { dismiss() }
                }
            }
            if task.setupCount > 1 {
                Text("Different camera or display settings. Showing the most complete setup.").foregroundStyle(.orange)
            }
            Text(task.poses.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @discardableResult private func save(_ mutate: (inout CollectionProgram) -> Void) -> Bool {
        do {
            var value = library.program
            mutate(&value)
            try library.saveProgram(value)
            failure = nil
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}

struct RestPanel: View {
    let workspace: Workspace
    let model: AppModel
    let report: RecordingReport
    private var wizard: RecordingWizard { workspace.wizard }

    var body: some View {
        @Bindable var state = wizard
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let start = wizard.restStarted {
                    Text(report.remainingSeconds == nil ? "Rest" : "Capture paused").bold()
                    Text(start, style: .timer).monospacedDigit().frame(width: 84)
                }
                Spacer()
                Toggle("My eyes feel tired", isOn: $state.eyesTired)
            }
            if report.usable && report.scenario.split != "test" && RecordingReport.restSuggested(report.visits) {
                Text("Several recent answers were wrong or late. Consider resting before the next step.")
                    .foregroundStyle(.orange)
            }
            if wizard.eyesTired {
                Text("Rest for at least a minute to reset the reminder. Continue when your eyes feel comfortable.")
            } else if let remaining = report.remainingSeconds, wizard.saved, !report.missing.isEmpty {
                Text(
                    "\(remaining) s left. Resume in a new segment. Check the time limit and enable optional sources again."
                )
            } else if wizard.setup.collectionID != nil && wizard.saved {
                next
            }
        }.padding(.horizontal)
    }

    @ViewBuilder private var next: some View {
        let library = workspace.library
        if library.loading {
            ProgressView("Updating program…")
        } else if let error = library.problem ?? library.programError {
            Text(error)
        } else if library.root?.path == wizard.setup.root?.path, let task = library.nextTask {
            TaskButton(
                workspace: workspace, model: model, item: task,
                label: "Next · \(task.name.title) · \(task.profile.label)")
        } else if library.tasks.allSatisfy({ $0.remaining.isEmpty }) && !library.tasks.isEmpty {
            Text("Program complete")
        } else {
            Text("Check the program and today's split before continuing.")
        }
    }
}

private struct ProgramGrid: View {
    let tasks: [CollectionTask]
    let profiles: [CollectionProfile]
    @State private var pose = ""

    private var scenarios: [RecordingScenario.Name] {
        RecordingScenario.Name.allCases.filter { name in tasks.contains { $0.name == name } }
    }

    var body: some View {
        let poses = Set(tasks.flatMap { $0.steps.map { $0.pose.rawValue } })
        Picker("Requested head pose", selection: $pose) {
            Text("All poses").tag("")
            ForEach(poses.sorted(), id: \.self) { Text($0.capitalized).tag($0) }
        }
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
                GridRow {
                    Text("Light · Position · Distance")
                    ForEach(scenarios, id: \.self) { name in Text(name.title) }
                }.bold()
                ForEach(profiles) { profile in
                    GridRow {
                        Text(profile.label + " · " + profile.split)
                        ForEach(scenarios, id: \.self) { name in
                            cell(profile, name)
                        }
                    }
                }
            }.font(.caption).monospacedDigit().padding(.vertical, 6)
        }.onChange(of: poses) { if !poses.contains(pose) { pose = "" } }
    }

    @ViewBuilder private func cell(_ profile: CollectionProfile, _ name: RecordingScenario.Name) -> some View {
        if let item = tasks.first(where: { $0.profile.id == profile.id && $0.name == name }),
            let count = item.counts(pose: pose)
        {
            Text("\(count.done) / \(count.total)").frame(maxWidth: .infinity).padding(5)
                .background(
                    count.done == count.total
                        ? Color.green.opacity(0.20)
                        : count.done == 0 ? Color.secondary.opacity(0.09) : Color.orange.opacity(0.22),
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .accessibilityLabel("\(profile.label), \(name.title), \(count.done) of \(count.total) accepted")
        } else {
            Text("—").accessibilityLabel("Not scheduled")
        }
    }
}
