import SwiftUI

struct AccuracyMap: View {
    let session: AccuracyReport.Session
    let display: [Int]
    let eye: AccuracyReport.Eye
    let metric: AccuracyReport.Metric
    let p95: Bool
    @Binding var selected: Int?

    private func value(_ index: Int) -> Double? {
        session.targets[index].value(eye, metric, p95: p95)
    }

    var body: some View {
        let order = session.ranked(eye, metric, p95: p95)
        let active = selected.flatMap { order.indices.contains($0) ? $0 : nil } ?? order[0]
        let peak = metric == .coverage ? 100 : order.compactMap(value).max()
        VStack(spacing: 12) {
            plot(active, peak: peak)
            legend(peak)
            Picker("Target", selection: Binding(get: { active }, set: { selected = $0 })) {
                ForEach(order, id: \.self) { index in
                    Text(title(index)).tag(index)
                }
            }
            detail(active)
        }
    }

    private func title(_ index: Int) -> String {
        guard let point = session.targets[index].target else { return "" }
        return String(format: "#%d · X %.1f%%   Y %.1f%%", index + 1, point[0] * 100, point[1] * 100) + " · "
            + metric.format(value(index))
    }

    private func color(_ index: Int, peak: Double?) -> Color {
        guard let number = value(index), let peak else { return .gray }
        let ratio = peak > 0 ? number / peak : 0
        let risk = metric == .coverage ? 1 - ratio : ratio
        return Color(hue: 0.48 * (1 - risk), saturation: 0.78, brightness: 0.94)
    }

    private func plot(_ active: Int, peak: Double?) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Color(red: 0.055, green: 0.095, blue: 0.15)
                Canvas { context, bounds in
                    draw(&context, size: bounds)
                }
                ForEach(session.targets.indices, id: \.self) { index in
                    if let xy = session.targets[index].target {
                        Button {
                            selected = index
                        } label: {
                            Circle().fill(color(index, peak: peak))
                                .overlay {
                                    if value(index) == nil {
                                        Image(systemName: "xmark").font(.caption2.bold()).foregroundStyle(.white)
                                    }
                                }
                                .frame(width: 16, height: 16)
                                .overlay { Circle().stroke(.white, lineWidth: index == active ? 2 : 0.5) }
                                .padding(4)
                                .overlay { if index == active { Circle().stroke(.white, lineWidth: 1.5) } }
                        }.buttonStyle(.plain).help(title(index)).accessibilityLabel(title(index))
                            .position(x: xy[0] * size.width, y: xy[1] * size.height)
                    }
                }
            }
        }.aspectRatio(Double(display[0]) / Double(display[1]), contentMode: .fit)
            .frame(maxWidth: 720, maxHeight: 230).padding(5)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        for fraction in [0.25, 0.5, 0.75] {
            let x = fraction * size.width
            let y = fraction * size.height
            var grid = Path()
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 1)
        }
        guard eye != .binocular else { return }
        for group in session.targets {
            guard let target = group.target, let end = group.estimate(eye, display: display) else { continue }
            let x = end.x * size.width
            let y = end.y * size.height
            guard x.isFinite, y.isFinite else { continue }
            var line = Path()
            line.move(to: CGPoint(x: target[0] * size.width, y: target[1] * size.height))
            line.addLine(to: CGPoint(x: x, y: y))
            context.stroke(line, with: .color(.white), lineWidth: 1.5)
            context.stroke(
                Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(.white), lineWidth: 1.5)
        }
    }

    private func legend(_ peak: Double?) -> some View {
        VStack(spacing: 4) {
            HStack {
                if let peak, peak > 0 {
                    Text(metric.format(0))
                    LinearGradient(
                        colors: (0...10).map { i in
                            let ratio = Double(metric == .coverage ? i : 10 - i) / 10
                            return Color(hue: 0.48 * ratio, saturation: 0.78, brightness: 0.94)
                        }, startPoint: .leading, endPoint: .trailing
                    ).frame(width: 120, height: 7).clipShape(Capsule())
                    Text(metric.format(peak))
                }
                if peak == 0 { Text("All measured errors are zero") }
                Label("Not measured", systemImage: "xmark.circle")
            }
            Text(
                eye == .binocular
                    ? "Select a target. Colors use this session’s range."
                    : "White lines point to mean estimates. X increases right, Y down.")
        }.font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func detail(_ index: Int) -> some View {
        let group = session.targets[index]
        let visits = session.fixations.filter { $0.target == group.target }
        AccuracySummary(group: group)
        if let bias = group.score(eye).biasPx {
            LabeledContent("Mean bias · X / Y", value: String(format: "%+.1f / %+.1f px", bias[0], bias[1]))
        }
        if let checks = group.score(eye).diagnostic {
            DisclosureGroup("Target · half-budget diagnostics") {
                ForEach(checks.keys.sorted(), id: \.self) { key in
                    LabeledContent(key.replacing("_", with: " ").capitalized, value: checks[key] ?? "")
                }
            }
        }
        DisclosureGroup("Fixations · \(visits.count) · paired median / P95") {
            ForEach(visits, id: \.index) { visit in
                let result = visit.binocular
                LabeledContent(
                    "#\(visit.index) · \(visit.pose) · \(result.frames) frames",
                    value: AccuracyReport.Metric.screen.range(result.screenPx) + " · "
                        + AccuracyReport.Metric.direction.range(result.directionDeg))
            }
        }
    }
}
