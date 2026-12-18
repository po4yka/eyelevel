import SwiftUI

struct AreaResults: View {
    let areas: [GazeArea]
    let trace: GazeTrace
    let samples: ArraySlice<GazeTrace.Sample>
    let events: [GazeEvent]
    let eye: GazeTrace.Eye
    let display: [Int]
    @State private var copied = false

    var body: some View {
        let stats = GazeDistribution(trace, areas: areas, start: samples.first?.time ?? 0, events: events)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Gaze distribution").font(.headline)
                Spacer()
                Button(copied ? "Copied" : "Copy JSON") { copy(stats) }
                    .disabled(stats.total == 0)
            }
            if stats.total > 0 {
                table(stats)
                transitions(stats)
            } else {
                Text("No connected on-screen measurements in this interval.")
            }
            Text(
                "Share of observed screen time. First visit from interval start. Fixations show count and time within each area. A fixation can span areas."
            )
            .foregroundStyle(.secondary)
        }.font(.caption)
            .task(id: copied) {
                if copied {
                    try? await Task.sleep(for: .seconds(1))
                    copied = false
                }
            }
    }

    @ViewBuilder private func table(_ stats: GazeDistribution) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(stats.rows.indices, id: \.self) { i in
                    Rectangle().fill(i == areas.count ? Color.gray : GazeArea.tint(i))
                        .frame(width: proxy.size.width * stats.rows[i].share)
                        .help(name(i))
                }
            }
        }.frame(height: 10).clipShape(Capsule()).accessibilityHidden(true)
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("Area")
                Text("Dwell")
                Text("Share")
                Text("Visits")
                Text("First")
                Text("Fixations")
            }.foregroundStyle(.secondary)
            ForEach(stats.rows.indices, id: \.self) { index in
                row(stats.rows[index], index: index)
            }
        }.monospacedDigit()
    }

    private func name(_ i: Int) -> String {
        i == areas.count ? "Outside" : areas[i].title(i)
    }

    private func seconds(_ value: Double) -> String { String(format: "%.3f s", value) }

    private func row(_ value: GazeDistribution.Row, index: Int) -> some View {
        let color = index == areas.count ? Color.gray : GazeArea.tint(index)
        return GridRow {
            HStack {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name(index)).lineLimit(1).help(name(index))
            }
            Text(seconds(value.seconds))
            Text(value.share, format: .percent.precision(.fractionLength(1)))
            Text("\(value.visits)")
            Text(value.first.map(seconds) ?? "—")
            Text("\(value.fixations) · \(seconds(value.fixedSeconds))")
        }
    }

    private func transitions(_ stats: GazeDistribution) -> some View {
        DisclosureGroup("Transitions") {
            let links = stats.rows.indices.flatMap { source in
                stats.rows.indices.compactMap { target -> String? in
                    let count = stats.transitions[source][target]
                    return count > 0 ? "\(name(source)) → \(name(target)) · \(count)" : nil
                }
            }
            if links.isEmpty { Text("No transitions in this interval.") }
            ForEach(links, id: \.self) { Text($0) }
        }
    }

    private func copy(_ stats: GazeDistribution) {
        guard
            let data = try? JSONEncoder().encode(
                AreaSummary(
                    areas: areas, distribution: stats, missing: trace.missing, offscreen: trace.offscreen,
                    eye: eye.rawValue, display: display, interval: [samples.first?.time ?? 0, samples.last?.time ?? 0])),
            let json = String(data: data, encoding: .utf8)
        else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(json, forType: .string)
    }
}

private struct AreaSummary: Encodable {
    let areas: [GazeArea]
    let distribution: GazeDistribution
    let missing, offscreen: Int
    let eye: String
    let display: [Int]
    let interval: [Double]
}
