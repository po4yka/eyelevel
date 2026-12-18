import SwiftUI

struct AreaStudyView: View {
    let study: AreaStudy
    @State private var first = 0
    @State private var second: Int
    @State private var area = 0
    @State private var metric = AreaStudy.Metric.share
    @State private var copied = false

    init(study: AreaStudy) {
        self.study = study
        _second = State(initialValue: study.sessions.count - 1)
    }

    private func title(_ i: Int) -> String {
        let result = study.sessions[i]
        return "\(i + 1) · \(result.day) · \(result.scenario) · \(result.session)"
    }

    private func region(_ index: Int) -> String {
        index == study.areas.count ? "Outside" : study.areas[index].title(index)
    }

    private func tint(_ index: Int) -> Color {
        index == study.areas.count ? .gray : GazeArea.tint(index)
    }

    var body: some View {
        let a = study.sessions[first]
        let b = study.sessions[second]
        Section("Distribution by area") {
            if study.sessions.count > 1 {
                sessionPicker("A", first, other: second)
                sessionPicker("B", second, other: first)
                if a.scenario != b.scenario || a.fit != b.fit {
                    Label(
                        "Different scenario or calibration session. Check the recording conditions.",
                        systemImage: "exclamationmark.triangle")
                }
            }
            ReportExport(label: "Export comparison…") {
                ReportBook.comparison(study, first: first, second: second, area: area, metric: metric)
            }
            coverage("A", a)
            if first != second { coverage("B", b) }
            Picker("Compare", selection: $metric) {
                ForEach(AreaStudy.Metric.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }
            differences(a, b)
            if first != second, a.distribution.total > 0, b.distribution.total > 0 {
                transitions(a.distribution, b.distribution)
            }
            Text(
                "Share uses connected time on screen. Counts and seconds depend on recording length. A dash means no measurement or no first visit."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
        Section("Change over time") {
            Picker("Area", selection: $area) {
                ForEach(0...study.areas.count, id: \.self) { Text(region($0)) }
            }
            Text("Share of observed time · start to end of each recording").font(.caption)
            timeline("A", a)
            if first != second { timeline("B", b) }
            Text("Each column spans the same fraction of its session. A dash marks a gap. Select a column for details.")
                .font(.caption).foregroundStyle(.secondary)
        }
        overview
            .onChange(of: study.bins) {
                selectedColumn = 0
                copied = false
            }
            .onChange(of: study.eye) { copied = false }
    }

    private func transitions(_ a: GazeDistribution, _ b: GazeDistribution) -> some View {
        DisclosureGroup("Transitions · A → B") {
            let lines = a.rows.indices.flatMap { source in
                a.rows.indices.compactMap { target -> String? in
                    let x = a.transitions[source][target]
                    let y = b.transitions[source][target]
                    guard x > 0 || y > 0 else { return nil }
                    return "\(region(source)) → \(region(target)) · \(x) → \(y)"
                }
            }
            if lines.isEmpty { Text("No transitions observed.") }
            ForEach(lines, id: \.self) { Text($0) }
        }.font(.caption)
    }

    private func sessionPicker(_ label: String, _ index: Int, other: Int) -> some View {
        Picker(
            label,
            selection: Binding(
                get: { index },
                set: { value in
                    if value == other {
                        (first, second) = (second, first)
                    } else if label == "A" {
                        first = value
                    } else {
                        second = value
                    }
                    copied = false
                })
        ) {
            ForEach(study.sessions.indices, id: \.self) { i in Text(title(i)).tag(i) }
        }
    }

    private func coverage(_ label: String, _ result: AreaStudy.Result) -> some View {
        let observed = result.distribution.total
        let percent = result.duration > 0 ? observed / result.duration * 100 : 0
        return Text(
            label
                + String(
                    format: " · %.2f / %.2f s observed (%.1f%%) · %d missing · %d off screen",
                    observed, result.duration, percent, result.missing, result.offscreen)
        )
        .monospacedDigit().font(.caption)
    }

    private func formatted(_ value: Double?, delta: Bool = false) -> String {
        guard let value else { return "—" }
        let decimals = metric == .visits || metric == .fixations ? 0 : (metric == .share ? 1 : 3)
        return String(format: delta ? "%+.*f" : "%.*f", decimals, value)
    }

    private func differences(_ a: AreaStudy.Result, _ b: AreaStudy.Result) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
            GridRow {
                Text("Area")
                Text("A")
                if first != second {
                    Text("B")
                    Text(metric == .share ? "B − A (pp)" : "B − A")
                }
            }.foregroundStyle(.secondary)
            ForEach(0...study.areas.count, id: \.self) { i in
                let x = metric.value(a, at: i)
                let y = metric.value(b, at: i)
                GridRow {
                    HStack {
                        Circle().fill(tint(i)).frame(width: 9, height: 9)
                        Text(region(i)).lineLimit(1).help(region(i))
                    }
                    Text(formatted(x))
                    if first != second {
                        Text(formatted(y))
                        Text(formatted(metric.delta(a, b, at: i), delta: true)).bold()
                    }
                }
            }
        }.font(.callout).monospacedDigit()
    }

    @State private var selectedColumn = 0
    private var column: Int { min(selectedColumn, study.bins - 1) }

    private func timeline(_ label: String, _ result: AreaStudy.Result) -> some View {
        let width = result.duration / Double(study.bins)
        let interval = result.intervals[column]
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                ForEach(result.intervals.indices, id: \.self) { i in
                    let share = result.intervals[i].share(area)
                    Button {
                        selectedColumn = i
                    } label: {
                        GeometryReader { proxy in
                            ZStack(alignment: .bottom) {
                                Rectangle().fill(.secondary.opacity(0.12))
                                if let share {
                                    Rectangle().fill(tint(area)).frame(height: proxy.size.height * share)
                                } else {
                                    Text("—").frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }.overlay { if i == column { Rectangle().stroke(Color.accentColor, lineWidth: 2) } }
                        }
                    }.buttonStyle(.plain).accessibilityLabel("\(label) interval \(i + 1)")
                        .accessibilityValue(share.map { String(format: "%.1f%%", $0 * 100) } ?? "No measurement")
                }
            }.frame(height: 52)
            let time = String(format: "%.2f–%.2f s", width * Double(column), width * Double(column + 1))
            let value = interval.share(area).map { String(format: "%.1f%%", $0 * 100) } ?? "—"
            Text("\(label) · \(time) · \(value) · " + String(format: "%.3f s observed", interval.observed))
                .font(.caption).monospacedDigit()
        }
    }

    private var overview: some View {
        Section("All sessions · by date") {
            Text("\(region(area)) · \(metric.rawValue)").font(.headline)
            let scale = metric == .share ? 100 : study.sessions.compactMap { metric.value($0, at: area) }.max() ?? 0
            ForEach(study.sessions.indices, id: \.self) { i in
                let value = metric.value(study.sessions[i], at: area)
                HStack {
                    Text(title(i)).lineLimit(1).help(title(i))
                    Spacer()
                    if let value {
                        ProgressView(value: value, total: max(0.0001, scale)).frame(width: 120)
                    }
                    Text(formatted(value)).monospacedDigit()
                }
            }
            Button(copied ? "Copied comparison" : "Copy comparison JSON") {
                guard
                    let data = try? JSONEncoder().encode(
                        study.export(first: first, second: second)),
                    let text = String(data: data, encoding: .utf8)
                else { return }
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

}
