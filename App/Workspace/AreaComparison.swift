import SwiftUI
import UniformTypeIdentifiers

struct AreaComparison: View {
    let report: AccuracyReport
    let display: [Int]
    @AppStorage private var layout: Data
    @State private var extra: AccuracyReport?
    @State private var loading = false
    @State private var warning: String?
    @State private var eye = GazeTrace.Eye.binocular
    @State private var bins = 10
    @State private var study: AreaStudy?
    @State private var failed = false
    @State private var completed: Request?

    init(report: AccuracyReport, display: [Int]) {
        self.report = report
        self.display = display
        _layout = AppStorage(wrappedValue: Data(), GazeArea.layoutKey(display))
    }

    private struct Request: Hashable {
        let layout: Data
        let eye: GazeTrace.Eye
        let bins: Int
        let extra: UUID?
    }

    var body: some View {
        let areas = GazeArea.load(layout)
        let inputs = report.studyInputs + (extra.map { report.additionalInputs(from: $0) } ?? [])
        let request = Request(layout: layout, eye: eye, bins: bins, extra: extra?.id)
        Section("Compare sessions · full recordings") {
            sources(inputs.count)
            if areas.isEmpty {
                Text("Turn off comparison and draw areas on the gaze map, or start with two equal regions.")
                Button("Split in two") {
                    layout = (try? JSONEncoder().encode(GazeArea.halves)) ?? Data()
                }
            }
            Picker("Eye", selection: $eye) {
                ForEach(GazeTrace.Eye.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.pickerStyle(.segmented)
            Picker("Intervals per session", selection: $bins) {
                ForEach([5, 10, 20], id: \.self) { Text("\($0)") }
            }.pickerStyle(.segmented)
        }
        .task(id: request) {
            failed = false
            guard !inputs.isEmpty, !areas.isEmpty else { return }
            do {
                let result = try await AreaStudy.analyze(inputs, areas: areas, display: display, eye: eye, bins: bins)
                try Task.checkCancellation()
                completed = request
                study = result
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        if !areas.isEmpty && !inputs.isEmpty {
            if let study, let completed, completed.extra == request.extra, completed.layout == request.layout, !failed {
                AreaStudyView(study: study)
                    .disabled(request != completed)
                    .opacity(request == completed ? 1 : 0.5)
            } else if failed {
                Text("Could not compare these sessions.")
            } else {
                ProgressView("Calculating distributions…")
            }
        }
    }

    @ViewBuilder private func sources(_ count: Int) -> some View {
        HStack {
            Text("\(count) sessions · \(display[0]) × \(display[1])")
            Spacer()
            Button(extra == nil ? "Add report…" : "Replace second report…") { open() }
                .disabled(loading)
            if extra != nil {
                Button("Remove") {
                    extra = nil
                    warning = nil
                }.disabled(loading)
            }
        }
        if loading { ProgressView() }
        if let warning { Label(warning, systemImage: "exclamationmark.triangle") }
        if count < 2 {
            Text(
                "For a comparison, open two distinct evaluation sessions with frame coordinates at the same resolution."
            )
        }
        let excluded = (report.sessions?.count ?? 0) + (extra?.sessions?.count ?? 0) - count
        if excluded > 0 { Text("\(excluded) skipped · repeated session ID or missing trace.") }
        if let extra, (extra.fixedBaseline != nil) != (report.fixedBaseline != nil) {
            Text("Reports use different head compensation settings.")
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = AppText.text("Choose another personal gaze evaluation at the same display resolution.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loading = true
        warning = nil
        Task {
            defer { loading = false }
            do {
                guard case .accuracy(let other) = try await WorkspaceReport.read(url), !other.instrument else {
                    warning = "Choose a personal gaze evaluation."
                    return
                }
                guard other.displayPixels == display else {
                    warning = "Display resolution differs from the open report."
                    return
                }
                guard !report.additionalInputs(from: other).isEmpty else {
                    warning = "No additional sessions with frame coordinates."
                    return
                }
                extra = other
            } catch {
                warning = "Cannot read this report. Choose a valid local evaluation up to 32 MiB."
            }
        }
    }
}
