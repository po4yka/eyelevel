import SwiftUI

extension RecordingScenario.Name {
    var title: String {
        switch self {
        case .grid: "Gaze grid"
        case .head: "Head movement"
        case .fine: "Fine calibration"
        case .camera: "Camera contact"
        case .free: "Natural behavior"
        case .pilot: "Quick check"
        case .eyelids: "Eyelids"
        case .occlusions: "Occlusions"
        }
    }
}

struct Overview: View {
    let model: AppModel
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                banner
                HStack(alignment: .top, spacing: 16) {
                    card(
                        .coverage, value: coverage,
                        note: workspace.report.map { "Report from " + $0.day } ?? "Open a local report")
                    card(
                        .live,
                        value: model.publishing ? "Streaming" : (model.isRunning ? "Tracking locally" : "Stopped"),
                        note: model.cameras.first { $0.id == model.cameraID }?.name ?? "No camera selected")
                }
                recent
            }.padding(28).frame(maxWidth: 980, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private var coverage: String {
        guard let report = workspace.report else { return "No report" }
        return "\(report.coveredCells) of \(report.requiredCells)"
    }

    private func card(_ item: Destination, value: String, note: String) -> some View {
        Button {
            workspace.destination = item
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(item.rawValue, systemImage: item.icon).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                Text(note).foregroundStyle(.secondary).lineLimit(1).help(note)
            }.padding(18).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var banner: some View {
        let resume = workspace.wizard.hasDraft && !workspace.wizard.busy
        let next = workspace.report?.next
        let done = workspace.report != nil && next == nil
        let review = workspace.report != nil && workspace.recommendation == nil
        let name = next?.scenario ?? workspace.plan.name
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    resume
                        ? "RECORDING DRAFT"
                        : workspace.report == nil ? "GET STARTED" : done ? "COVERAGE" : "NEXT RECORDING"
                )
                .font(.caption.bold()).tracking(1.6).foregroundStyle(.cyan)
                Text(resume ? workspace.plan.name.title : done ? "Plan complete" : name.title).font(.largeTitle.bold())
                Text(resume ? "Your setup is available until you quit Eyelevel." : subtitle).fixedSize(
                    horizontal: false, vertical: true)
                Button(resume ? "Resume setup" : review ? "Review coverage" : "Prepare session") {
                    if review && !resume { workspace.destination = .coverage } else { workspace.prepare() }
                }.buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 6)
            }.foregroundStyle(.white)
            Spacer()
            TargetGrid().frame(width: 174, height: 138).accessibilityHidden(true)
        }
        .padding(26)
        .background(
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.15, blue: 0.24), Color(red: 0.04, green: 0.32, blue: 0.37)],
                startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 20))
    }

    private var subtitle: String {
        guard let report = workspace.report else { return "Plan a single-camera session or rehearse without capture." }
        if workspace.coverageStale || report.day != GuidedCatalog.today {
            return "Generate a new coverage report before using its recommendations."
        }
        guard let next = report.next else { return "All conditions in the selected report have been met." }
        return "\(next.split.capitalized) · \(next.suggestedSeconds) s suggested · "
            + (next.canRecordToday ? "Available on \(report.day)" : "Use another day")
    }

    @ViewBuilder private var recent: some View {
        HStack {
            Text("Recent sessions").font(.title2.bold())
            Spacer()
            Button("View all") {
                workspace.library.selection = nil
                workspace.destination = .sessions
            }
        }
        if workspace.library.root != nil {
            if workspace.library.rows.isEmpty { Text("No sessions in the selected folder.") }
            ForEach(workspace.library.rows.prefix(4)) { row in
                Button {
                    workspace.library.selection = row.id
                    workspace.destination = .sessions
                } label: {
                    LibraryRow(row: row)
                }.buttonStyle(.plain)
            }
        } else if let report = workspace.report, !report.sessions.isEmpty {
            SessionRows(report: report, limit: 4)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    workspace.report == nil
                        ? "Choose a data folder in Sessions or open a coverage report."
                        : "This report contains no sessions."
                )
                .foregroundStyle(.secondary)
                HStack {
                    Button("Open report…", action: workspace.loadReport).disabled(workspace.reading)
                    Button("Open local player") { openWindow(id: "player") }
                }
            }
        }
    }
}

private struct TargetGrid: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for radius: CGFloat in [20, 44, 68] {
                context.stroke(
                    Path(
                        ellipseIn: CGRect(
                            x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                    with: .color(.cyan.opacity(0.3)))
            }
            for x in FixationPlan.positions {
                for y in FixationPlan.positions {
                    let dot = CGRect(x: x * size.width - 2, y: y * size.height - 2, width: 4, height: 4)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.7)))
                }
            }
            context.stroke(
                Path(ellipseIn: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)), with: .color(.cyan),
                lineWidth: 3)
        }
    }
}
