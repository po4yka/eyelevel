import SwiftUI

extension RecordingScenario.Name {
    var title: String {
        let key =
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
        return AppText.text(key)
    }
}

struct Overview: View {
    let model: AppModel
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow
    @State private var program = false
    @State private var available: Int64?
    @State private var selected: String?
    @State private var month = Date()
    @State private var today = GuidedCatalog.today
    private var library: SessionLibrary { workspace.library }
    private var data: DashboardData { library.dashboard }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    DashboardBanner(workspace: workspace, model: model, program: $program)
                }
                if library.loading { ProgressView("Reading local sessions…") }
                if let error = library.problem ?? library.programError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if library.root != nil && library.problem == nil && !library.loading {
                    metrics
                    activity
                } else if !library.loading {
                    empty
                }
                if !library.loading, library.problem == nil, library.rows.count > 1, selected == nil {
                    DisclosureGroup("Previous recordings") {
                        ForEach(library.rows.dropFirst().prefix(3)) { row in recording(row).padding(.vertical, 5) }
                    }.workspacePanel()
                }
                shortcuts
            }.padding(22).frame(maxWidth: 1040, alignment: .leading).frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $program) { CollectionView(workspace: workspace, model: model).eyelevelWindow() }
        .onChange(of: library.root) {
            selected = nil
            month = Date()
        }
        .task(id: library.loading ? nil : library.root) { await updateSpace() }
    }

    private var activity: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                calendar.frame(minWidth: 282)
                history.frame(minWidth: 310, maxWidth: .infinity)
            }
            VStack(spacing: 16) {
                history
                calendar
            }
        }
    }

    private func updateSpace() async {
        available = nil
        guard !library.loading, let root = library.root else { return }
        while !Task.isCancelled {
            let bytes = await Task.detached(priority: .utility) { try? RecordingSpace.available(root) }.value
            guard !Task.isCancelled else { return }
            if today != GuidedCatalog.today {
                today = GuidedCatalog.today
                if selected == nil { month = Date() }
            }
            available = bytes
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    private var heading: some View {
        HStack {
            Text("Recording dashboard").font(.title.bold())
            Spacer()
            if let root = library.root {
                Button("Refresh", systemImage: "arrow.clockwise") { library.refresh(root) }
                    .labelStyle(.iconOnly).help("Refresh local sessions").disabled(library.loading)
            }
            Button("Recording planner…") { program = true }
        }
    }

    private var metrics: some View {
        HStack(alignment: .top, spacing: 14) {
            metric(
                "Sessions", icon: "film", value: String(library.rows.count),
                note: AppText.format("Today %lld · Active days %lld", data.byDay[today]?.count ?? 0, data.byDay.count)
            )
            metric(
                "Recorded", icon: "clock", value: data.measured == 0 ? "—" : DashboardData.time(data.seconds),
                note: library.rows.isEmpty
                    ? "No sessions yet" : AppText.format("With reports %lld of %lld", data.measured, library.rows.count)
            )
            metric(
                "Free space", icon: "externaldrive", value: available.map(Self.bytes) ?? "—",
                note: available != nil ? "Recording volume" : "Volume unavailable")
        }
    }

    private func metric(_ title: String, icon: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(LocalizedStringKey(title), systemImage: icon).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            Text(AppText.text(note)).font(.caption).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
    }

    private var calendar: some View {
        DashboardCalendar(data: data, month: $month, selected: $selected)
            .frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(selected ?? AppText.text("Latest recording")).font(.headline)
                Spacer()
                if selected != nil { Button("Clear") { selected = nil } }
                Button("View all") { sessions(nil) }
            }
            if let selected {
                let rows = data.byDay[selected] ?? []
                if rows.isEmpty { Text("No recordings for this day.") }
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(rows) { row in recording(row) }
                }
            } else if let row = library.rows.first {
                recording(row)
            } else {
                Text("Your first saved session will appear here.").foregroundStyle(.secondary)
            }
            if data.remaining > 0 && selected == nil {
                Divider()
                forecast
            }
        }.frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
    }

    private func recording(_ row: LibrarySession) -> some View {
        Button {
            sessions(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(RecordingScenario.Name(rawValue: row.scenario)?.title ?? row.id.lastPathComponent)
                        .fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                Text(row.dashboardDetail)
                    .font(.caption).foregroundStyle(.secondary)
                Label(row.dashboardStatus, systemImage: row.status == .complete ? "checkmark.circle" : "info.circle")
                    .foregroundStyle(row.status == .invalid ? Color.orange : Color.primary)
                if let error = row.verificationFailure ?? row.problem { Text(error).font(.caption).lineLimit(3) }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var forecast: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Remaining program", systemImage: "chart.bar").font(.headline)
            Text("HD \(Self.bytes(data.hdBytes))  ·  Full HD \(Self.bytes(data.fullHDBytes))").monospacedDigit()
            Text("Estimated camera storage with reserve. Screen and audio are extra.").font(.caption).foregroundStyle(
                .secondary)
            if let available, available < data.fullHDBytes {
                Label(
                    available < data.hdBytes
                        ? "Plan more space for the full program." : "Full HD may exceed free space.",
                    systemImage: "exclamationmark.triangle"
                ).foregroundStyle(.orange).font(.caption)
            }
        }
    }

    private static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func sessions(_ folder: URL?) {
        library.selection = folder
        workspace.destination = .sessions
    }

    @ViewBuilder private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Local recordings", systemImage: "folder").font(.headline)
            Text("Choose your data folder to see activity, recording time and saved progress.").foregroundStyle(
                .secondary)
            Button("Choose data folder…", action: library.choose)
        }.frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
        if let report = workspace.report, !report.sessions.isEmpty { SessionRows(report: report, limit: 4) }
    }

    private var shortcuts: some View {
        ViewThatFits(in: .horizontal) {
            HStack { links }
            VStack(alignment: .leading) { links }
        }
    }

    @ViewBuilder private var links: some View {
        Button(
            AppText.text("Coverage") + " · "
                + (workspace.report.map { "\($0.coveredCells)/\($0.requiredCells)" } ?? AppText.text("No report"))
        ) {
            workspace.destination = .coverage
        }
        Button(
            AppText.text("Live Camera") + " · "
                + AppText.text(model.publishing ? "Streaming" : model.isRunning ? "Tracking locally" : "Stopped")
        ) {
            workspace.destination = .live
        }
        Button("Open report…", action: workspace.loadReport).disabled(workspace.reading)
        Button("Open local player") { openWindow(id: "player") }
    }
}
