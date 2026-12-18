import SwiftUI

struct DashboardBanner: View {
    let workspace: Workspace
    let model: AppModel
    @Binding var program: Bool
    private var library: SessionLibrary { workspace.library }
    private var wizard: RecordingWizard { workspace.wizard }

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                action
            }.frame(maxWidth: .infinity, alignment: .leading)
            if library.problem == nil, !library.loading, let fraction = library.dashboard.fraction {
                progress(fraction)
            } else {
                Image(systemName: "viewfinder.circle").font(.system(size: 78, weight: .ultraLight))
                    .foregroundStyle(.cyan).accessibilityHidden(true)
            }
        }.foregroundStyle(.white).padding(22)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.14, blue: 0.24),
                        Color(red: 0.02, green: 0.33, blue: 0.37),
                    ],
                    startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private var action: some View {
        if wizard.busy || wizard.hasDraft {
            content(
                wizard.busy ? "In progress" : "Recording draft", wizard.setup.plan.name.title,
                wizard.busy
                    ? "Return to the active recording wizard." : "Your setup is available until you quit Eyelevel.",
                wizard.busy ? "Return to recording" : "Resume setup"
            ) { workspace.destination = .record }
        } else if library.loading {
            Text("Loading local progress…").font(.title2.bold())
        } else if library.problem != nil || library.programError != nil {
            content(
                "Local library", "Check the data folder", "Refresh your sessions before continuing.", "Open program"
            ) { program = true }
        } else if let task = library.nextTask {
            next(task)
        } else if !library.tasks.isEmpty {
            let done = library.dashboard.remaining == 0
            content(
                "Recording program", done ? "Program complete" : "Next session on another day",
                done
                    ? "All scheduled steps have been accepted."
                    : "Today's split is \(library.todaySplit ?? "unavailable"). Keep each day in one split.",
                "Review program"
            ) { program = true }
        } else if let row = library.rows.first, row.paused, row.status == .partial {
            content(
                "Paused session", RecordingScenario.Name(rawValue: row.scenario)?.title ?? "Recording",
                row.dashboardStatus, "Review and resume"
            ) {
                library.selection = row.id
                workspace.destination = .sessions
            }
        } else {
            manual
        }
    }

    @ViewBuilder private func next(_ task: CollectionTask) -> some View {
        if let camera = model.cameras.first(where: { CameraModeKey.key($0.id) == task.profile.camera }),
            let root = library.root
        {
            let details = "\(task.profile.label) · \(task.profile.split)"
            let estimate = DashboardData.time(Double(task.estimatedSeconds))
            content(
                task.remainingSeconds == nil ? "Next in program" : "Paused in program", task.name.title,
                "\(details)\n\(task.remaining.count) steps left · Est. \(estimate)", "Continue program"
            ) {
                guard let current = library.nextTask, current.id == task.id, library.root == root,
                    workspace.allowNewPlan()
                else { return }
                wizard.prepareCollection(
                    current, root: root, cameraID: camera.id, minutes: library.program.breakMinutes)
                workspace.destination = .record
            }
        } else {
            content(
                "Camera unavailable", task.name.title,
                "Connect the camera for \(task.profile.label) or choose another task.", "Review program"
            ) { program = true }
        }
    }

    @ViewBuilder private var manual: some View {
        if let report = workspace.report, workspace.recommendation == nil {
            let stale = workspace.coverageStale || report.day != GuidedCatalog.today
            content(
                "Coverage",
                stale ? "Refresh coverage" : report.next == nil ? "Coverage complete" : "Choose another day",
                "Report from \(report.day)", "Review coverage"
            ) { workspace.destination = .coverage }
        } else {
            let next = workspace.recommendation
            content(
                next == nil ? "Single-camera session" : "Coverage recommendation",
                next?.scenario.title ?? workspace.plan.name.title,
                next.map { "\($0.split.capitalized) · \($0.suggestedSeconds) s suggested" }
                    ?? "Plan a session or rehearse without capture.", "Prepare session", action: workspace.prepare)
        }
    }

    private func content(
        _ eyebrow: String, _ title: String, _ note: String, _ button: String,
        action: @escaping () -> Void
    ) -> some View {
        Group {
            Text(eyebrow.uppercased()).font(.caption.bold()).tracking(1.4).foregroundStyle(.cyan)
            Text(title).font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
            Text(note).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).controlSize(.large).buttonStyle(.borderedProminent)
                .disabled(workspace.rehearsing).padding(.top, 4)
        }
    }

    private func progress(_ fraction: Double) -> some View {
        let data = library.dashboard
        let percent = data.percent
        return VStack(spacing: 9) {
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 8)
                Circle().trim(from: 0, to: fraction).stroke(.cyan, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(percent)%").font(.title.bold()).monospacedDigit()
            }.frame(width: 94, height: 94).padding(5)
            Text("\(data.completed) / \(data.total) scenarios").bold()
            Text("\(data.remaining) remaining").foregroundStyle(.white.opacity(0.8))
        }.font(.caption).accessibilityElement(children: .combine)
    }
}

struct DashboardCalendar: View {
    let data: DashboardData
    @Binding var month: Date
    @Binding var selected: String?

    var body: some View {
        let page = ActivityMonth(date: month)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("Previous month", systemImage: "chevron.left") { advance(-1, page) }.labelStyle(.iconOnly)
                Button(page.first.formatted(.dateTime.month().year())) {
                    month = Date()
                    selected = nil
                }
                .buttonStyle(.plain).help("Go to this month")
                Button("Next month", systemImage: "chevron.right") { advance(1, page) }
                    .labelStyle(.iconOnly).disabled(
                        page.calendar.isDate(Date(), equalTo: page.first, toGranularity: .month))
            }
            let symbols = page.calendar.shortStandaloneWeekdaySymbols
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    Text(symbols[(i + Calendar.current.firstWeekday - 1) % 7]).font(.caption2).foregroundStyle(
                        .secondary)
                }
                ForEach(0..<page.padding, id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(page.days, id: \.self) { day in cell(day) }
            }
            Text("Select a marked day to view its sessions.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func advance(_ offset: Int, _ page: ActivityMonth) {
        month = page.calendar.date(byAdding: .month, value: offset, to: page.first) ?? month
        selected = nil
    }

    private func cell(_ day: String) -> some View {
        let count = data.byDay[day]?.count ?? 0
        let active = selected == day
        return Button {
            selected = active ? nil : day
        } label: {
            Text(String(Int(day.suffix(2)) ?? 0)).font(.callout.monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(
                    active ? Color.accentColor : Color.teal.opacity(count > 0 ? 0.20 : 0),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .foregroundStyle(active ? Color.white : Color.primary)
                .overlay(alignment: .bottom) {
                    if count > 0 {
                        Circle().fill(active ? Color.white : Color.teal).frame(width: 4, height: 4).padding(.bottom, 2)
                    }
                }
                .overlay { if day == GuidedCatalog.today { RoundedRectangle(cornerRadius: 6).stroke(.teal) } }
        }.buttonStyle(.plain).disabled(count == 0)
            .accessibilityLabel("\(day), \(count) sessions").accessibilityAddTraits(active ? .isSelected : [])
            .help("\(day) · \(count) sessions")
    }
}
