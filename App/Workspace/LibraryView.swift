import SwiftUI

struct LibraryView: View {
    let workspace: Workspace
    @Bindable var library: SessionLibrary
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let folder = library.selection {
                SessionView(folder: folder, workspace: workspace, model: model).id(folder)
            } else {
                controls
                if let problem = library.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").padding().textSelection(.enabled)
                }
                if library.loading {
                    ProgressView("Reading local sessions…").frame(maxHeight: .infinity)
                } else if library.rows.isEmpty {
                    empty
                } else {
                    results
                }
            }
        }
    }

    private var controls: some View {
        HStack {
            Button("Choose data folder…", action: library.choose)
            if let root = library.root {
                Text(root.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(root.path)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { library.refresh(root) }
                    .keyboardShortcut("r").disabled(library.loading)
                Button("Forget folder", systemImage: "xmark.circle", action: library.close)
                    .labelStyle(.iconOnly).help("Forget folder without removing recordings")
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(library.root == nil ? "Session library" : "No sessions yet", systemImage: "film.stack")
        } description: {
            Text("Choose a data folder to browse local recordings in gaze. Video stays on this Mac.")
        } actions: {
            Button(workspace.wizard.hasDraft ? "Resume setup" : "Prepare session", action: workspace.prepare)
            if workspace.report != nil {
                Button("View coverage report") { workspace.destination = .coverage }
            }
        }
    }

    private var results: some View {
        let items = library.filter.apply(library.rows)
        return VStack(spacing: 0) {
            filters
            Divider()
            if items.isEmpty {
                ContentUnavailableView(
                    "No matching sessions", systemImage: "magnifyingglass",
                    description: Text("Reset filters or change the search."))
            } else {
                List(items) { row in
                    Button {
                        library.selection = row.id
                    } label: {
                        LibraryRow(row: row)
                    }
                    .buttonStyle(.plain)
                }.listStyle(.inset)
            }
            Divider()
            HStack {
                Text("\(items.count) of \(library.rows.count) sessions")
                Spacer()
                Text(
                    ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.bytes }, countStyle: .file)
                        + " in frame files")
            }.foregroundStyle(.secondary).padding()
        }
    }

    @ViewBuilder private var filters: some View {
        HStack {
            TextField("Search date, lighting, camera or folder", text: $library.filter.text)
            Button(library.filter.oldestFirst ? "Oldest first" : "Newest first") {
                library.filter.oldestFirst.toggle()
            }
            Button("Reset") { library.filter = .init() }
        }.padding(.horizontal)
        HStack {
            picker("Scenario", \.scenario, $library.filter.scenario)
            picker("Split", \.split, $library.filter.split)
            picker("Camera", \.camera, $library.filter.camera)
            picker("Status", \.status.rawValue, $library.filter.status)
        }.padding()
    }

    private func picker(_ title: String, _ key: KeyPath<LibrarySession, String>, _ value: Binding<String>) -> some View
    {
        let options = Set(library.rows.map { $0[keyPath: key] }).subtracting([""]).sorted()
        return Picker(LocalizedStringKey(title), selection: value) {
            Text(LocalizedStringKey(title)).tag("")
            ForEach(options, id: \.self) { option in
                Text(title == "Camera" ? String(option.prefix(16)) : AppText.text(option)).tag(option)
            }
        }.labelsHidden().accessibilityLabel(LocalizedStringKey(title))
    }
}

struct LibraryRow: View {
    let row: LibrarySession

    var body: some View {
        HStack(spacing: 12) {
            if row.hasScreen {
                Image(systemName: "display").accessibilityLabel("Includes screen recording").help(
                    "Includes screen recording")
            }
            Image(systemName: symbol).foregroundStyle(row.status == .complete ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    RecordingScenario.Name(rawValue: row.scenario)?.title
                        ?? (row.scenario.isEmpty ? row.id.lastPathComponent : row.scenario.capitalized)
                )
                .bold().lineLimit(1)
                Text(
                    [row.started, row.split, row.position ?? "", row.lighting, String(row.camera.prefix(8))].filter {
                        !$0.isEmpty
                    }.joined(
                        separator: " · ")
                )
                .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(LocalizedStringKey(row.status.rawValue))
                if let missing = row.missing, missing > 0 {
                    Text("\(missing) to repeat").foregroundStyle(.secondary)
                } else if let frames = row.frames {
                    Text("\(frames) frames").foregroundStyle(.secondary)
                }
            }
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }.padding(.vertical, 6).contentShape(Rectangle()).help(
            row.verificationFailure ?? row.problem ?? row.id.lastPathComponent)
    }

    private var symbol: String {
        switch row.status {
        case .complete: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .unknown: "questionmark.circle"
        case .invalid: "exclamationmark.triangle"
        }
    }
}
