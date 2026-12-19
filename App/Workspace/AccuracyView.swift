import SwiftUI

struct AccuracyView: View {
    let report: AccuracyReport
    let prepare: (AccuracyRecommendation.Candidate) -> Void
    @State private var comparing = false
    @State private var conditions = false
    @State private var sessionIndex = 0
    @State private var eye = AccuracyReport.Eye.binocular
    @State private var metric: AccuracyReport.Metric
    @State private var p95 = false
    @State private var selected: Int?

    init(report: AccuracyReport, prepare: @escaping (AccuracyRecommendation.Candidate) -> Void) {
        self.prepare = prepare
        self.report = report
        _metric = State(initialValue: report.geometryMm == nil ? .screen : .direction)
    }

    var body: some View {
        if !comparing && !conditions {
            ReportExport(label: "Export accuracy…") { ReportBook.accuracy(report, eye: eye, metric: metric, p95: p95) }
        }
        if let sessions = report.sessions, let display = report.displayPixels {
            if !report.instrument {
                Section {
                    Toggle("Compare tracking conditions", isOn: $conditions).onChange(of: conditions) {
                        if conditions { comparing = false }
                    }
                    Toggle("Compare gaze distribution", isOn: $comparing).onChange(of: comparing) {
                        if comparing { conditions = false }
                    }
                }
            }
            if conditions {
                AccuracyConditionsView(report: report, prepare: prepare).id(report.id)
            } else if comparing {
                AreaComparison(report: report, display: display)
            } else {
                analysis(sessions, display: display)
            }
        }
        Section(comparing || conditions ? "Original report · Median / P95" : "All sessions · Median / P95") {
            if let fit = report.fit {
                HStack {
                    Text("Fit · \(fit.day)").help(fit.session)
                    Spacer()
                    Text("Sessions · \(report.sessions?.count ?? 0)")
                }
            }
            if report.fixedBaseline != nil { Text("Head motion compensation").bold() }
            AccuracySummary(group: report.pooled)
            if let baseline = report.fixedBaseline {
                Text("Fixed head · same evaluation frames").bold()
                AccuracySummary(group: baseline)
                Text(
                    "The fixed map uses only the level block. Both results exclude frames outside the calibrated head range from error statistics. They count as missing in coverage."
                )
                .foregroundStyle(.secondary)
            }
            Text("All sessions · Median / P95 by frame. The paired result uses the larger error on paired frames.")
                .foregroundStyle(.secondary).font(.callout)
            if report.geometryMm == nil {
                Label(
                    "Direction not measured. Supply measured display and eye geometry for degrees.",
                    systemImage: "ruler")
            }
        }
        if let comparison = report.stabilization {
            SmoothingComparison(original: report.pooled, filtered: comparison)
        }
        if report.instrument {
            Section("Pooled instrument diagnostics") { components(report.pooled) }
        }
    }

    @ViewBuilder private func analysis(_ sessions: [AccuracyReport.Session], display: [Int]) -> some View {
        let session = sessions[sessionIndex]
        Section {
            Picker("Session", selection: $sessionIndex) {
                ForEach(sessions.indices, id: \.self) { i in
                    Text("\(i+1) · \(sessions[i].day) · \(sessions[i].scenario) · \(sessions[i].session)")
                }
            }.onChange(of: sessionIndex) { selected = nil }
        }
        if let events = session.gazeEvents {
            GazeEventTimeline(session: session.session, log: events, display: display).id(session.session)
        }
        Section("Target map") {
            Picker("Eye", selection: $eye) {
                ForEach(AccuracyReport.Eye.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.pickerStyle(.segmented)
            HStack {
                Picker("Metric", selection: $metric) {
                    ForEach(AccuracyReport.Metric.allCases, id: \.self) { item in
                        if report.geometryMm != nil || item == .screen || item == .coverage {
                            Text(LocalizedStringKey(item.rawValue)).tag(item)
                        }
                    }
                }
                Picker("Statistic", selection: $p95) {
                    Text("Median").tag(false)
                    Text("P95").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(metric == .coverage)
            }
            if session.targets.isEmpty {
                Text("No eligible fixation frames in this session.")
            } else {
                AccuracyMap(session: session, display: display, eye: eye, metric: metric, p95: p95, selected: $selected)
            }
        }
        Section("Session · \(session.day)") {
            AccuracySummary(group: session.overall)
            components(session.overall)
        }
        comparisons(sessions)
    }

    @ViewBuilder private func comparisons(_ sessions: [AccuracyReport.Session]) -> some View {
        let session = sessions[sessionIndex]
        if sessions.count > 1 {
            Section("Sessions · " + comparisonTitle) {
                let peak = scale(sessions.map(\.overall))
                ForEach(sessions.indices, id: \.self) { index in
                    Button {
                        sessionIndex = index
                        selected = nil
                    } label: {
                        bar("\(index + 1) · \(sessions[index].day)", sessions[index].overall, peak: peak)
                    }.buttonStyle(.plain).help("Show this session on the map")
                }
            }
        }
        if !session.poses.isEmpty {
            Section("Instructed head pose · " + comparisonTitle) {
                let peak = scale(Array(session.poses.values))
                ForEach(session.poses.keys.sorted(), id: \.self) { key in
                    if let group = session.poses[key] {
                        bar(key, group, peak: peak)
                    }
                }
            }
        }
    }

    private var comparisonTitle: String {
        let statistic = metric == .coverage ? "" : (p95 ? " · P95" : " · Median")
        return eye.rawValue + " · " + metric.rawValue + statistic
    }

    private func scale(_ groups: [AccuracyReport.Group]) -> Double {
        metric == .coverage ? 100 : groups.compactMap { $0.value(eye, metric, p95: p95) }.max() ?? 0
    }

    private func bar(_ title: String, _ group: AccuracyReport.Group, peak: Double) -> some View {
        let value = group.value(eye, metric, p95: p95)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text("\(group.score(eye).frames) / \(group.eligibleFrames) frames").foregroundStyle(.secondary)
                Text(metric.format(value)).monospacedDigit().bold()
            }
            if let value {
                ProgressView(value: peak > 0 ? value / peak : 0).progressViewStyle(.linear)
                    .accessibilityLabel(title).accessibilityValue(metric.format(value))
            }
        }.contentShape(Rectangle())
    }

    @ViewBuilder private func components(_ group: AccuracyReport.Group) -> some View {
        let score = group.score(eye)
        Text("\(AppText.text(eye.rawValue)) · Median / P95").font(.headline)
        if let bias = score.biasPx {
            LabeledContent("Mean bias · X / Y", value: String(format: "%+.1f / %+.1f px", bias[0], bias[1]))
        }
        if let jitter = score.jitterPx {
            jitterRow(jitter, metric: .screen)
        }
        if report.geometryMm != nil {
            LabeledContent("Horizontal", value: AccuracyReport.Metric.direction.range(score.horizontalDeg))
            LabeledContent("Vertical", value: AccuracyReport.Metric.direction.range(score.verticalDeg))
            if eye != .binocular {
                LabeledContent("Up", value: AccuracyReport.Metric.direction.range(score.verticalUpDeg))
                LabeledContent("Down", value: AccuracyReport.Metric.direction.range(score.verticalDownDeg))
            }
            if let jitter = score.jitterDeg { jitterRow(jitter, metric: .direction) }
        }
        if report.instrument, let diagnostic = score.diagnostic {
            Text("Half-budget diagnostics for this group").font(.headline)
            ForEach(diagnostic.keys.sorted(), id: \.self) { key in
                LabeledContent(key.replacing("_", with: " ").capitalized, value: diagnostic[key] ?? "")
            }
        }
    }

    private func jitterRow(_ jitter: AccuracyReport.Jitter, metric: AccuracyReport.Metric) -> some View {
        VStack(alignment: .leading) {
            Text("Within-fixation jitter · \(jitter.fixations) fixations").bold()
            LabeledContent("Horizontal", value: metric.range(jitter.horizontal))
            LabeledContent("Vertical", value: metric.range(jitter.vertical))
        }
    }
}

private struct SmoothingComparison: View {
    let original: AccuracyReport.Group
    let filtered: AccuracyReport.Stabilization

    var body: some View {
        Section(AppText.format("Gaze smoothing · %@", AppText.text(filtered.mode.title))) {
            Text("Filtered error · Median / P95").bold()
            AccuracySummary(group: filtered.pooled)
            Text("Within-fixation jitter · Median / P95").bold()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Eye")
                    Text("Original")
                    Text(LocalizedStringKey(filtered.mode.title))
                }.foregroundStyle(.secondary)
                ForEach([AccuracyReport.Eye.right, .left], id: \.self) { eye in
                    let before = original.score(eye)
                    let after = filtered.pooled.score(eye)
                    jitter(eye, before.jitterPx, after.jitterPx, .screen)
                    if before.jitterDeg != nil { jitter(eye, before.jitterDeg, after.jitterDeg, .direction) }
                }
            }.monospacedDigit()
            Text("The target map and session results use the original estimates. Both summaries use the same frames.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func jitter(
        _ eye: AccuracyReport.Eye, _ a: AccuracyReport.Jitter?, _ b: AccuracyReport.Jitter?,
        _ metric: AccuracyReport.Metric
    ) -> some View {
        Group {
            GridRow {
                Text(eye.rawValue + " · X")
                Text(metric.range(a?.horizontal))
                Text(metric.range(b?.horizontal))
            }
            GridRow {
                Text(eye.rawValue + " · Y")
                Text(metric.range(a?.vertical))
                Text(metric.range(b?.vertical))
            }
        }
    }
}

struct AccuracySummary: View {
    let group: AccuracyReport.Group

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Eye")
                Text("Frames")
                Text("Screen · px")
                Text("Direction · °")
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(AccuracyReport.Eye.allCases, id: \.self) { eye in
                let result = group.score(eye)
                GridRow {
                    Text(LocalizedStringKey(eye.rawValue)).bold()
                    Text("\(result.frames) / \(group.eligibleFrames)")
                    Text(AccuracyReport.Metric.screen.range(result.screenPx))
                    Text(AccuracyReport.Metric.direction.range(result.directionDeg))
                }
            }
        }.monospacedDigit().help("Available / eligible frames. Errors show median / P95.")
    }
}

extension AccuracyReport.Metric {
    func range(_ stats: AccuracyReport.Stats?) -> String {
        guard let stats else { return "Not measured" }
        return String(format: "%.2f / %.2f", stats.median, stats.p95) + unit
    }
}
