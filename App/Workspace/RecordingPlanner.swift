import SwiftUI

struct RecordingPlanner: View {
    let workspace: Workspace
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var day = Date()
    @State private var first = Date()
    @State private var filter = Filter.all
    @Binding var selection: String?
    @State private var confirm = false
    @State private var query = ""
    @State private var failure: String?
    private var library: SessionLibrary { workspace.library }

    private enum Filter: String, CaseIterable {
        case all = "All scenarios"
        case date = "Selected day"
        case open = "Unscheduled"
        case partial = "In progress"
        case late = "Overdue"
        case done = "Complete"
    }

    private func key(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    private var visible: [CollectionTask] {
        let target = key(day)
        let today = GuidedCatalog.today
        return library.tasks.filter { task in
            let text = task.profile.label + " " + task.name.title + " " + task.profile.split
            guard query.isEmpty || text.localizedCaseInsensitiveContains(query) else { return false }
            switch filter {
            case .all: return true
            case .date: return task.day == target
            case .open: return task.day == nil && !task.remaining.isEmpty
            case .partial: return task.prior != nil && !task.remaining.isEmpty
            case .late: return (task.day ?? today) < today && !task.remaining.isEmpty
            case .done: return task.remaining.isEmpty
            }
        }.sorted { ($0.remaining.isEmpty ? "~~" : $0.day ?? "~") < ($1.remaining.isEmpty ? "~~" : $1.day ?? "~") }
    }

    var body: some View {
        let tasks = visible
        let current = tasks.first { $0.id == selection } ?? tasks.first
        VStack(spacing: 10) {
            calendar
            HStack {
                TextField("Search scenario, lighting, angle or split", text: $query)
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
                }.fixedSize()
                Text("\(tasks.count) of \(library.tasks.count)").foregroundStyle(.secondary)
            }
            Divider()
            if let current {
                HStack(alignment: .top, spacing: 12) {
                    queue(tasks, current: current)
                    Divider()
                    ScrollView { detail(current) }.frame(width: 258)
                }
            } else {
                ContentUnavailableView {
                    Label("No matching scenarios", systemImage: "calendar")
                } actions: {
                    Button("Show all scenarios") {
                        query = ""
                        filter = .all
                    }
                }
            }
        }.padding(.horizontal).padding(.bottom)
            .onChange(of: current?.id) { failure = nil }
            .onChange(of: day) { failure = nil }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                day = Date()
                first = day
            }
    }

    private func queue(_ tasks: [CollectionTask], current: CollectionTask) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(tasks) { task in
                        row(task, selected: current.id == task.id)
                    }
                }
            }.frame(maxWidth: .infinity)
                .onChange(of: tasks.map(\.id), initial: true) {
                    proxy.scrollTo(current.id, anchor: .center)
                }
        }
    }
}

extension RecordingPlanner {
    private var calendar: some View {
        HStack(spacing: 6) {
            Button {
                shift(-7)
            } label: {
                Image(systemName: "chevron.left")
            }.help("Previous week")
            ForEach(0..<7, id: \.self) { offset in
                if let date = Calendar.current.date(byAdding: .day, value: offset, to: first) {
                    dayButton(date)
                }
            }
            Button {
                shift(7)
            } label: {
                Image(systemName: "chevron.right")
            }.help("Next week")
            Button("Today") {
                day = Date()
                first = day
            }
        }
    }

    private func shift(_ days: Int) {
        first = Calendar.current.date(byAdding: .day, value: days, to: first) ?? first
        day = Calendar.current.date(byAdding: .day, value: days, to: day) ?? first
    }

    private func dayButton(_ date: Date) -> some View {
        let stamp = key(date)
        let items = library.tasks.filter { $0.day == stamp && !$0.available(on: stamp).isEmpty }
        let selected = stamp == key(day)
        let duration = items.reduce(0) { $0 + $1.estimatedSeconds(on: stamp) }
        return Button {
            day = date
            filter = .date
        } label: {
            VStack(spacing: 3) {
                Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated)).font(.caption.bold())
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(items.isEmpty ? AppText.text("Free") : AppText.format("%lld left", items.count))
                Text(items.isEmpty ? "—" : AppText.format("~%lld min", (duration + 59) / 60)).foregroundStyle(
                    .secondary)
            }.font(.caption).frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(
                    selected ? InterfaceStyle.accent.opacity(0.15) : Color.secondary.opacity(0.07),
                    in: InterfaceStyle.selection
                )
                .overlay { if selected { InterfaceStyle.selection.stroke(InterfaceStyle.accent) } }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .help(stamp + " · " + (items.first?.profile.split ?? "No pending tasks"))
    }

    private func row(_ task: CollectionTask, selected: Bool) -> some View {
        let complete = task.remaining.isEmpty
        let overdue = !complete && (task.day ?? "~") < GuidedCatalog.today
        let icon = complete ? "checkmark.circle.fill" : task.prior == nil ? "circle" : "circle.lefthalf.filled"
        return Button {
            selection = task.id
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(complete ? Color.green : InterfaceStyle.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.name.title).bold()
                    Text(task.profile.label).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(complete ? AppText.text("Complete") : task.day ?? AppText.text("Unscheduled")).font(.caption)
                    Text(
                        overdue
                            ? AppText.text("Overdue")
                            : AppText.format("%lld/%lld steps", task.completed, task.steps.count)
                    )
                    .foregroundStyle(overdue ? Color.orange : Color.secondary).font(.caption)
                }
            }.padding(9).background(
                selected ? InterfaceStyle.accent.opacity(0.16) : Color.clear,
                in: InterfaceStyle.selection
            ).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func detail(_ task: CollectionTask) -> some View {
        let camera = model.cameras.first { CameraModeKey.key($0.id) == task.profile.camera }
        return VStack(alignment: .leading, spacing: 8) {
            Text(task.name.title).font(.headline)
            Text(task.profile.label).font(.callout)
            if let placement = task.profile.placement { PlacementSummary(placement: placement) }
            Text(
                "\(camera?.name ?? String(task.profile.camera.prefix(10))) · \(task.profile.split) · Seed \(task.profile.seed)"
            )
            .foregroundStyle(.secondary).font(.caption)
            ProgressView(value: Double(task.completed), total: Double(task.steps.count))
            Text("\(task.completed) of \(task.steps.count) accepted · \(task.day ?? AppText.text("Unscheduled"))").font(
                .caption)
            if !task.remaining.isEmpty {
                let seconds = task.estimatedSeconds(on: max(task.day ?? "", GuidedCatalog.today))
                if seconds > 0 {
                    Text(
                        "Est. \(DashboardData.time(Double(seconds))) · Rest every \(library.program.breakMinutes) min"
                    )
                    .font(.caption)
                }
                TaskButton(
                    workspace: workspace, model: model, item: task,
                    label: task.prior == nil ? "Prepare recording" : "Continue recording"
                ) { dismiss() }
                Divider()
                scheduling(task)
            }
            if task.setupCount > 1 { Text("Showing the most complete setup.").foregroundStyle(.orange) }
            Text(task.poses.map { AppText.text($0) }.joined(separator: " · ")).font(.caption).foregroundStyle(
                .secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
    }

    private func scheduling(_ task: CollectionTask) -> some View {
        let group = library.tasks.filter { $0.profile.id == task.profile.id && !$0.remaining.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            DatePicker("Plan for", selection: targetDate(task), displayedComponents: .date)
            let past = key(day) < GuidedCatalog.today
            HStack {
                Button("Schedule scenario") { schedule([task], date: key(day)) }
                    .disabled(past || task.day == key(day))
                if task.day != nil { Button("Remove date") { schedule([task], date: nil) } }
            }.controlSize(.small)
            if past {
                Text("Select today or a future date to schedule.")
            } else if group.count > 1 {
                Button("Schedule profile (\(group.count) unfinished)…") { confirm = true }
                    .confirmationDialog(
                        "Move all unfinished scenarios in this profile to \(key(day))?",
                        isPresented: $confirm
                    ) {
                        Button("Schedule profile") { schedule(group, date: key(day), selected: task.id) }
                    }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
    }

    private func targetDate(_ task: CollectionTask) -> Binding<Date> {
        Binding(
            get: { day },
            set: { value in
                selection = task.id
                filter = .all
                day = value
                first = value
            })
    }

    private func schedule(_ tasks: [CollectionTask], date: String?, selected: String? = nil) {
        do {
            var program = library.program
            try program.schedule(tasks, on: date, today: GuidedCatalog.today, split: library.todaySplit)
            try library.saveProgram(program)
            selection = selected ?? tasks.first?.id
            filter = .all
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
