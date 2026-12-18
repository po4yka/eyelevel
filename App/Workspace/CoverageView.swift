import SwiftUI

struct CoverageView: View {
    let workspace: Workspace
    let model: AppModel
    let report: SessionReport
    @State private var deviceIndex = 0
    @State private var groupIndex = 0
    @State private var split = ""
    @State private var light = ""
    @State private var onlyGaps = false
    @State private var selected: Int?
    @State private var expanded = false

    private var device: CoverageSetup { report.setups[deviceIndex] }
    private var group: CoverageGroup { device.groups[groupIndex] }
    private var action: SessionReport.Suggestion? {
        report.actions.first { $0.key == device.key(group) }
    }
    private var visible: [Int] {
        device.groups.indices.filter { i in
            let item = device.groups[i]
            return (split.isEmpty || split == item.split) && (light.isEmpty || light == item.lighting)
                && (!onlyGaps || item.missingCells > 0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    filters
                    if visible.contains(groupIndex) {
                        groupMenu
                        ReportExport(label: "Export selected goal…") { ReportBook.coverage(device, group: group) }
                        CoverageMap(group: group, selected: $selected)
                        if let action { recommendation(action) }
                    } else {
                        ContentUnavailableView(
                            "No matching goals", systemImage: "line.3.horizontal.decrease",
                            description: Text("Change the filters to see other conditions."))
                    }
                    Divider()
                    comparison
                    history
                    Button("Open session library") {
                        workspace.library.selection = nil
                        workspace.destination = .sessions
                    }
                }.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 960).frame(maxWidth: .infinity)
            }
        }.onAppear {
            if selected == nil, let next = report.next { focus(next) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(report.coveredCells) of \(report.requiredCells) conditions met").font(.title2.bold())
                Spacer()
                Button("Open report…", action: workspace.loadReport).disabled(workspace.reading)
            }
            ProgressView(value: Double(report.coveredCells), total: Double(report.requiredCells)).tint(
                InterfaceStyle.accent)
            HStack {
                Text("Snapshot · \(report.day) · \(report.sessions.count) sessions").foregroundStyle(.secondary)
                Spacer()
                if let next = report.next {
                    Button("Next recommendation") { focus(next) }
                } else {
                    Label("Plan complete", systemImage: "checkmark.circle")
                }
            }
            if workspace.coverageStale {
                Label("Recording ended. Generate and open a new report.", systemImage: "clock")
            }
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(
                "Setup",
                selection: Binding(
                    get: { deviceIndex },
                    set: { index in
                        deviceIndex = index
                        resetFilters()
                    })
            ) {
                ForEach(report.setups.indices, id: \.self) { index in
                    Text(setupName(index)).tag(index)
                }
            }
            if let key = device.setup, let config = device.configuration {
                if let position = config.position { LabeledContent("Camera position", value: position) }
                Text(
                    "Setup \(key.prefix(10)) · Zoom \(config.zoom) · Lens profile \(config.calibrated ? "present" : "absent") · Screen \(config.screenMeasured ? "measured" : "unmeasured")"
                )
                .font(.caption).foregroundStyle(.secondary).help(key + "\n" + config.mode)
            }
            goalFilters
        }
    }

    private var goalFilters: some View {
        HStack {
            Picker("Split", selection: $split) {
                Text("All splits").tag("")
                ForEach(Set(device.groups.map(\.split)).sorted(), id: \.self) { Text($0.capitalized).tag($0) }
            }
            if device.groups.contains(where: { $0.lighting != nil }) {
                Picker("Light", selection: $light) {
                    Text("All lighting").tag("")
                    ForEach(Set(device.groups.compactMap(\.lighting)).sorted(), id: \.self) { Text($0).tag($0) }
                }
            }
            Toggle("Gaps only", isOn: $onlyGaps).toggleStyle(.checkbox)
        }.onChange(of: visible) { if !visible.contains(groupIndex) { choose(visible.first ?? 0) } }
    }

    private var groupMenu: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Goal", selection: Binding(get: { groupIndex }, set: choose)) {
                ForEach(visible, id: \.self) { i in
                    let item = device.groups[i]
                    Text(
                        "\(item.scenario.title) · \(item.split) · \(item.lighting ?? "pooled") · \(item.coveredCells)/\(item.cells.count)"
                    ).tag(i)
                }
            }
            Text(
                "\(group.missingCells) missing · Visits required per condition  \(group.visits) · Distinct days  \(group.days)"
            )
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func recommendation(_ item: SessionReport.Suggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let current = !workspace.coverageStale && report.day == GuidedCatalog.today
            let message = item.canRecordToday ? "Available on \(report.day)" : "Plan for another day"
            Label(current ? message : "Generate a new report for today", systemImage: "calendar")
                .font(.headline)
            Text(
                "\(item.split.capitalized) · Seed \(item.seed) · \(item.rounds) rounds · \(item.suggestedSeconds) s for the full plan"
            )
            HStack {
                Button("Prepare missing steps") { prepare(item, missing: true) }.buttonStyle(.borderedProminent)
                Button("Prepare full plan") { prepare(item, missing: false) }
            }.disabled(!current || !item.canRecordToday || workspace.wizard.busy || workspace.rehearsing)
        }
    }

    private var comparison: some View {
        DisclosureGroup("Compare goals · \(visible.count)") {
            LazyVStack(spacing: 10) {
                ForEach(visible, id: \.self) { index in
                    let item = device.groups[index]
                    Button {
                        choose(index)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.scenario.title).bold()
                                Text([item.split, item.lighting].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(width: 165, alignment: .leading)
                            ProgressView(value: Double(item.coveredCells), total: Double(item.cells.count))
                                .tint(InterfaceStyle.accent)
                            Text("\(item.coveredCells)/\(item.cells.count)").monospacedDigit().frame(width: 62)
                            Image(systemName: groupIndex == index ? "checkmark.circle.fill" : "circle")
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.top, 10)
        }
    }

    private var history: some View {
        DisclosureGroup(
            "Sessions in snapshot · \(report.sessions.count(where: { !$0.excluded.isEmpty })) excluded",
            isExpanded: $expanded
        ) {
            LazyVStack(spacing: 10) { SessionRows(report: report) }.padding(.top, 8)
        }
    }

    private func setupName(_ index: Int) -> String {
        let setup = report.setups[index]
        let name = model.cameras.first { CameraModeKey.key($0.id) == setup.camera }?.name
        let camera = name ?? setup.camera.map { String($0.prefix(12)) } ?? "Unspecified camera"
        let mode = setup.configuration?.mode.split(separator: ",").first.map(String.init)
        return "\(index + 1) · \(camera.prefix(24)) · \(mode ?? "No recordings")"
    }

    private func choose(_ index: Int) {
        groupIndex = index
        selected = group.firstGap
    }

    private func resetFilters() {
        split = ""
        light = ""
        onlyGaps = false
        choose(0)
    }

    private func focus(_ item: SessionReport.Suggestion) {
        for (i, setup) in report.setups.enumerated() {
            if let j = setup.groups.firstIndex(where: { setup.key($0) == item.key }) {
                deviceIndex = i
                resetFilters()
                choose(j)
                return
            }
        }
    }

    private func prepare(_ item: SessionReport.Suggestion, missing: Bool) {
        do {
            guard !workspace.coverageStale, item.canRecordToday, report.day == GuidedCatalog.today else {
                throw LocalFailure("Generate a current report with an available plan.")
            }
            let plan =
                missing
                ? try group.missingPlan(item, on: report.day)
                : SessionPlan(
                    name: item.scenario, split: item.split, seed: item.seed, rounds: item.rounds)
            let camera = model.cameras.first { CameraModeKey.key($0.id) == item.camera }
            let wizard = workspace.wizard
            guard workspace.allowNewPlan() else { return }
            wizard.configure(plan, cameraID: item.camera == nil ? model.cameraID : camera?.id ?? "", next: item)
            if let config = device.configuration, camera != nil {
                wizard.setup.position = config.position ?? ""
                let format = config.mode.split(separator: ",").first.map(String.init) ?? ""
                let selector = format.replacingOccurrences(of: "active ", with: "")
                wizard.setup.format = wizard.formats.contains(selector) ? selector : ""
                if config.zoom != "unknown" { wizard.setup.zoom = config.zoom }
            }
            if !missing { wizard.setup.reportSeconds = item.suggestedSeconds }
            if let root = workspace.library.root { wizard.setup.root = root }
            wizard.problem = "Confirm the report setup, lighting, calibration and day before recording."
            workspace.destination = .record
        } catch { workspace.failure = error.localizedDescription }
    }
}
