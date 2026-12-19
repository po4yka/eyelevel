import SwiftUI
import UniformTypeIdentifiers

struct AccuracyConditionsView: View {
    let report: AccuracyReport
    let prepare: (AccuracyRecommendation.Candidate) -> Void
    @State private var study: AccuracyConditions?
    @State private var selection = AccuracyConditions.Selection(scenario: "")
    @State private var problem: String?
    @State private var loading = false

    var body: some View {
        Section("Tracking accuracy by condition") {
            if let study {
                HStack {
                    Button("Add reports…", action: open)
                    Button("Reset comparison", action: reset)
                    if loading { ProgressView().controlSize(.small) }
                }.disabled(loading)
                controls(study)
                let rows = study.rows(selection)
                if let first = rows.first {
                    let base = rows.first { $0.id == selection.reference } ?? first
                    Picker(
                        "Reference condition", selection: Binding(get: { base.id }, set: { selection.reference = $0 })
                    ) {
                        ForEach(rows) { row in Text(row.label).tag(row.id) }
                    }
                    let visible = rows.filter { selection.includes($0.id, relativeTo: base.id) }
                    AccuracyAdvice(advice: .init(study: study, selection: selection, base: base), prepare: prepare)
                        .disabled(loading)
                    ConditionScores(rows: visible, base: base, selection: selection)
                    ReportExport(label: "Export conditions…") {
                        ReportBook.conditions(study, rows: visible, base: base, selection: selection)
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(.orange) }
        }.onAppear { if study == nil { reset() } }
    }

    @ViewBuilder private func controls(_ data: AccuracyConditions) -> some View {
        Picker("Scenario", selection: $selection.scenario) {
            ForEach(data.scenarios, id: \.self) { Text($0) }
        }.onChange(of: selection.scenario) {
            selection.pose = nil
            selection.reference = nil
        }
        let poses = Set(data.entries.filter { $0.scenario == selection.scenario }.flatMap { $0.poses.keys })
        Picker("Head pose", selection: $selection.pose) {
            Text("All poses").tag(String?.none)
            ForEach(poses.sorted(), id: \.self) { Text(AppText.text($0)).tag(Optional($0)) }
        }
        Picker("Compare", selection: $selection.axis) {
            ForEach(AccuracyConditions.Selection.Axis.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
        }
        Toggle("Show each session separately", isOn: $selection.separateSessions)
            .onChange(of: selection.separateSessions) { selection.reference = nil }
        Picker("Eye", selection: $selection.eye) {
            ForEach(AccuracyReport.Eye.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
        }
        Picker("Metric", selection: $selection.metric) {
            ForEach(AccuracyReport.Metric.allCases, id: \.self) { metric in
                if data.geometry != nil || metric == .screen || metric == .coverage {
                    Text(LocalizedStringKey(metric.rawValue)).tag(metric)
                }
            }
        }
        Picker("Statistic", selection: $selection.p95) {
            Text("Median").tag(false)
            Text("P95").tag(true)
        }.pickerStyle(.segmented).disabled(selection.metric == .coverage)
    }

    private func reset() {
        do {
            let data = try AccuracyConditions(report)
            study = data
            selection = .init(
                scenario: data.entries.first?.scenario ?? "", metric: data.geometry == nil ? .screen : .direction)
            problem = nil
        } catch { problem = AppText.text(error.localizedDescription) }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, var updated = study else { return }
        let urls = panel.urls
        loading = true
        problem = nil
        Task {
            defer { loading = false }
            do {
                for url in urls {
                    guard case .accuracy(let next) = try await WorkspaceReport.read(url) else {
                        throw LocalFailure("Choose a personal gaze evaluation.")
                    }
                    try updated.append(AccuracyConditions(next))
                }
                study = updated
            } catch { problem = AppText.text(error.localizedDescription) }
        }
    }
}

extension AccuracyConditions.Row {
    var label: String {
        var parts = [id.position ?? "—", id.lighting ?? "—"]
        if let pose = entries.first?.placement {
            parts.append(AppText.format("Yaw %.1f° · Pitch %.1f° · Roll %.1f°", pose.yaw, pose.pitch, pose.roll))
            parts.append(AppText.format("XYZ %.1f / %.1f / %.1f mm", pose.x, pose.y, pose.z))
            parts.append(AppText.text(pose.source.rawValue))
        }
        if let distance = id.distance { parts.append(AppText.format("Distance %.1f mm", distance)) }
        if let arrangement = id.arrangement { parts.append(String(arrangement.prefix(8))) }
        if let session = id.session ?? id.unknown, let first = entries.first {
            parts.append(first.day + " · " + String(session.prefix(8)))
        }
        return parts.joined(separator: " · ")
    }
}

struct ConditionScores: View {
    let rows: [AccuracyConditions.Row]
    let base: AccuracyConditions.Row
    let selection: AccuracyConditions.Selection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Original estimates. Errors are means of session statistics. Coverage uses all eligible frames.")
            Text("Δ = condition − reference. Different training days, profiles or targets can affect the result.")
                .foregroundStyle(.secondary)
            if rows.count < 2 {
                Text("Add another compatible report or change the comparison filter.")
            }
            let peak = selection.metric == .coverage ? 100 : rows.compactMap(\.value).max() ?? 0
            ForEach(rows) { row in
                Divider()
                score(row, peak: peak)
                DisclosureGroup("Evaluation sessions") {
                    ForEach(row.entries, id: \.session) { entry in
                        detail(entry)
                    }
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func score(_ row: AccuracyConditions.Row, peak: Double) -> some View {
        let metric = selection.metric
        let delta = row.delta(from: base)
        let unit = metric == .coverage ? AppText.text("pp") : metric.unit
        return VStack(alignment: .leading, spacing: 4) {
            Text(row.label).font(.headline)
            HStack {
                Text(AppText.text(metric.format(row.value))).bold()
                if row.id == base.id {
                    Text("Reference condition").foregroundStyle(.secondary)
                } else if let delta {
                    Text(verbatim: String(format: "Δ %+.2f ", delta) + unit)
                }
            }
            if let value = row.value {
                GeometryReader { size in
                    Capsule().fill(.secondary.opacity(0.15)).overlay(alignment: .leading) {
                        Capsule().fill(row.id == base.id ? Color.secondary : Color.accentColor)
                            .frame(width: peak > 0 ? size.size.width * (value / peak) : 0)
                    }
                }.frame(height: 8).accessibilityHidden(true)
            }
            Text(
                AppText.format(
                    "Sessions %lld of %lld · Days %lld · Frames %lld/%lld · Coverage %@",
                    row.measured, row.entries.count, row.days, row.frames, row.eligible,
                    AppText.text(AccuracyReport.Metric.coverage.format(row.coverage))))
            if row.face != nil || row.scene != nil {
                Text(
                    AppText.format("Mean brightness · Face %@ · Scene %@", brightness(row.face), brightness(row.scene)))
            }
        }.monospacedDigit().font(.callout)
    }

    private func brightness(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }

    private func detail(_ entry: AccuracyConditions.Entry) -> some View {
        let group = selection.pose.map { entry.poses[$0] } ?? entry.overall
        let value = group?.value(selection.eye, selection.metric, p95: selection.p95)
        let coverage = group?.value(selection.eye, .coverage, p95: false)
        return VStack(alignment: .leading) {
            Text(verbatim: "\(entry.day) · \(entry.session)")
            Text(
                verbatim: AppText.text(selection.metric.format(value)) + " · "
                    + AppText.text(AccuracyReport.Metric.coverage.format(coverage)))
            if let light = entry.light {
                Text(
                    AppText.format(
                        "Mean brightness · Face %@ · Scene %@", brightness(light.face?.mean),
                        brightness(light.scene.mean)))
            }
            Text(AppText.format("Fit %@ · %@ · %@", entry.fitDay, entry.fitLighting ?? "—", entry.fit))
                .foregroundStyle(.secondary)
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}
