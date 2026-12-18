import SwiftUI
import UniformTypeIdentifiers

struct PlayerGazeSetup: View {
    let model: PlayerModel
    let timeline: PlayerTimeline
    let current: AccuracyReport?
    @Environment(\.dismiss) private var dismiss
    @State private var selected: AccuracyReport?
    @Binding var source: URL?
    @State private var selectionID = UUID()
    @State private var session = ""
    @State private var offset = "0"
    @State private var status: String?
    @State private var busy = false
    @State private var attaching = false
    private var movie: Bool { model.url?.hasDirectoryPath == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Synchronize gaze").font(.title2.bold())
            Text(
                movie
                    ? "Choose the session for this full-screen recording. The movie has no verified session identity."
                    : "The player checks the session, camera, display and every frame time. Gaze appears on the recorded display when available, or in a display inset."
            )
            reportButtons
            if let selected {
                Text(source?.lastPathComponent ?? "Accuracy report").foregroundStyle(.secondary)
                if movie {
                    alignment(selected)
                } else {
                    Text("Stream · \(timeline.sessionID?.uuidString ?? "Unknown")").font(.caption)
                }
            }
            if let status { Text(status).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(movie ? "Overlay on screen recording" : "Show synchronized gaze") { attaching = true }
                    .keyboardShortcut(.defaultAction).disabled(selected == nil || session.isEmpty)
            }
        }
        .padding(22).frame(width: 530).disabled(busy || attaching)
        .onAppear {
            if source == nil, let current { use(current) }
            if let screen = model.gaze?.screen { offset = String(screen.offset) }
        }
        .task(id: selectionID) { if let source { await read(source) } }
        .task(id: attaching) { if attaching { await attach() } }
    }

    private var reportButtons: some View {
        HStack {
            Button("Open gaze report…", action: choose)
            if let current {
                Button("Use Accuracy report") {
                    source = nil
                    use(current)
                }
            }
            if busy || attaching { ProgressView().controlSize(.small) }
        }
    }

    private func alignment(_ report: AccuracyReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Session", selection: $session) {
                ForEach(report.studyInputs, id: \.session) { item in
                    Text("\(item.day) · \(item.scenario) · \(item.session)").tag(item.session)
                }
            }
            HStack {
                TextField("Gaze time at movie start (s)", text: $offset)
                Button("Start gaze here") { offset = String(-timeline.elapsed(model.index)) }
            }
            Text(
                "Use 0 for matching starts. A negative value delays gaze. Use only uncropped video at the original speed."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        source = url
        selectionID = UUID()
    }

    private func use(_ report: AccuracyReport) {
        let inputs = report.studyInputs
        selected = report
        session = inputs.first(where: { $0.session == model.gaze?.session })?.session ?? inputs.first?.session ?? ""
        status = inputs.isEmpty ? "Choose a personal evaluation with per-frame gaze coordinates." : nil
    }

    private func read(_ url: URL) async {
        busy = true
        defer { busy = false }
        selected = nil
        do {
            guard case .accuracy(let report) = try await WorkspaceReport.read(url) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if !Task.isCancelled { use(report) }
        } catch {
            status = "Cannot open this report. Choose a local Accuracy JSON file up to 32 MiB."
        }
    }

    private func attach() async {
        defer { attaching = false }
        guard let selected, let frame = model.frame else { return }
        do {
            var screen: PlayerGaze.Screen?
            if movie {
                guard let time = Double(offset.replacingOccurrences(of: ",", with: ".")), time.isFinite else {
                    throw LocalFailure("Enter the time offset in seconds.")
                }
                screen = .init(
                    session: session, offset: time, aspect: Double(frame.source.width) / Double(frame.source.height))
            }
            let track = try await PlayerGaze.load(selected, timeline: timeline, screen: screen)
            try Task.checkCancellation()
            model.attach(track)
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
