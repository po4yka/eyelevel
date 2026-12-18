import SwiftUI

struct CoverageMap: View {
    let group: CoverageGroup
    @Binding var selected: Int?

    private var cell: CoverageCell {
        guard let selected, group.cells.indices.contains(selected) else { return group.cells[group.firstGap] }
        return group.cells[selected]
    }
    private var spatial: Bool { cell.target != nil }
    private var indices: [Int] {
        group.cells.indices.filter { group.cells[$0].pose == cell.pose && group.cells[$0].task == cell.task }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if spatial {
                HStack {
                    if Set(group.cells.map(\.pose)).count > 1 { selector("Pose", \.pose) }
                    if Set(group.cells.map(\.task)).count > 1 { selector("Task", \.task) }
                }
                positions
            } else {
                tasks
            }
            HStack(spacing: 14) {
                Label("Met", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                Label("Partial", systemImage: "circle.lefthalf.filled").foregroundStyle(.orange)
                Label("Missing", systemImage: "circle.dashed")
                Spacer()
                Text("Numbers show visits").foregroundStyle(.secondary)
            }.font(.caption)
            Divider()
            details
        }.padding(16).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }

    private func selector(_ label: String, _ path: KeyPath<CoverageCell, String>) -> some View {
        let values = Set(group.cells.map { $0[keyPath: path] }).sorted()
        return Picker(
            label,
            selection: Binding(
                get: { cell[keyPath: path] },
                set: { value in
                    let options = group.cells.indices.filter { i in
                        let candidate = group.cells[i]
                        return candidate[keyPath: path] == value
                            && (path == \.pose ? candidate.task == cell.task : candidate.pose == cell.pose)
                    }
                    selected = options.first { group.cells[$0].status != .complete } ?? options.first
                })
        ) {
            ForEach(values, id: \.self) { Text($0.capitalized).tag($0) }
        }
    }

    private var positions: some View {
        let targets = indices.compactMap { group.cells[$0].target }
        let xs = Set(targets.map { $0[0] }).sorted()
        let ys = Set(targets.map { $0[1] }).sorted()
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                Text("Y / X")
                ForEach(xs, id: \.self) { Text(percent($0)) }
            }
            ForEach(ys, id: \.self) { y in
                GridRow {
                    Text(percent(y))
                    ForEach(xs, id: \.self) { x in
                        if let i = indices.first(where: { group.cells[$0].target == [x, y] }) { tile(i) }
                    }
                }
            }
        }.font(.caption).monospacedDigit()
    }

    private var tasks: some View {
        let poses = Set(group.cells.map(\.pose)).sorted()
        let names = Set(group.cells.map(\.task)).sorted()
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                Text("Pose")
                ForEach(names, id: \.self) { Text($0.capitalized) }
            }
            ForEach(poses, id: \.self) { pose in
                GridRow {
                    Text(pose.capitalized)
                    ForEach(names, id: \.self) { name in
                        if let i = group.cells.firstIndex(where: { $0.task == name && $0.pose == pose }) { tile(i) }
                    }
                }
            }
        }.font(.caption)
    }

    private func tile(_ index: Int) -> some View {
        let item = group.cells[index]
        let color: Color = item.status == .complete ? .teal : item.status == .partial ? .orange : .secondary
        let icon =
            item.status == .complete
            ? "checkmark.circle.fill" : item.status == .partial ? "circle.lefthalf.filled" : "circle.dashed"
        return Button {
            selected = index
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(String(item.visits)).font(.body.bold()).monospacedDigit()
            }.frame(maxWidth: .infinity, minHeight: 31)
                .background(color.opacity(item.status == .missing ? 0.07 : 0.2), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7).stroke(
                        Color.accentColor, lineWidth: index == (selected ?? group.firstGap) ? 2 : 0)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(description(item))
            .accessibilityValue(
                "\(item.visits) visits, \(item.missingVisits) visits and \(item.missingDays) days missing"
            )
            .accessibilityAddTraits(index == (selected ?? group.firstGap) ? .isSelected : [])
            .help(description(item))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(description(cell)).font(.headline)
            Text(
                "\(cell.visits) visits · \(cell.days.count) days · \(cell.sessions) sessions · \(cell.frames) frames · \(String(format: "%.2f", cell.seconds)) s"
            )
            if cell.status != .complete {
                Text("Still needed · \(cell.missingVisits) visits · \(cell.missingDays) distinct days").bold()
            }
            if !cell.days.isEmpty { Text(cell.days.joined(separator: ", ")).foregroundStyle(.secondary) }
            if let counts = cell.quality {
                Text(
                    "Detector observations · "
                        + counts.keys.sorted().map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: " · "))
            }
        }.font(.callout).textSelection(.enabled)
    }

    private func description(_ item: CoverageCell) -> String {
        let position = item.target.map { " · X \(percent($0[0])) · Y \(percent($0[1]))" } ?? ""
        return item.task.capitalized + " · " + item.pose + position
    }

    private func percent(_ value: Double) -> String { String(format: "%.1f%%", value * 100) }
}
