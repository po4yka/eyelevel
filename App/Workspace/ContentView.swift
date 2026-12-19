import AVFoundation
import SwiftUI

struct ContentView: View {
    @AppStorage(AppText.languageKey) private var language = "system"
    let model: AppModel
    @Bindable var workspace: Workspace
    @State private var diagnostics = false

    var body: some View {
        NavigationSplitView {
            List(selection: $workspace.destination) {
                links([.overview, .live])
                Section("Collection") { links([.record, .sessions, .coverage]) }
                Section("Analysis") { links([.player, .detectors, .accuracy]) }
                Section { links([.settings]) }
            }
            .listStyle(.sidebar)
            .symbolRenderingMode(.hierarchical)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 280)
            .safeAreaInset(edge: .bottom) { status }
        } detail: {
            detail
                .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(Text(verbatim: AppText.text(workspace.destination.rawValue, language: language)))
                .toolbar { controls }
                .inspector(isPresented: $diagnostics) {
                    Diagnostics(model: model).inspectorColumnWidth(min: 270, ideal: 320, max: 420)
                }
        }
        .frame(minWidth: 800, minHeight: 520)
        .alert(
            "Eyelevel",
            isPresented: Binding(get: { workspace.failure != nil }, set: { if !$0 { workspace.failure = nil } })
        ) {
            Button("OK") { workspace.failure = nil }
        } message: {
            Text(AppText.text(workspace.failure ?? ""))
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
            model.refreshCameras()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
            model.refreshCameras()
        }
        .onChange(of: workspace.wizard.stage) {
            if workspace.wizard.stage == .finished, let root = workspace.wizard.setup.root {
                workspace.coverageStale = true
                workspace.library.refresh(root)
            }
        }
        .onDisappear { model.closeGaze() }
        .task {
            if CommandLine.arguments.contains("--live-gaze") { workspace.destination = .live }
            if let flag = CommandLine.arguments.firstIndex(of: "--accuracy-report"),
                let path = CommandLine.arguments.dropFirst(flag + 1).first, !path.hasPrefix("-")
            {
                workspace.destination = .accuracy
                workspace.openReport(URL(fileURLWithPath: path))
            }
            if CommandLine.arguments.contains("--calibrate-gaze") {
                workspace.destination = .accuracy
                workspace.calibration.presented = true
            }
            workspace.library.restore()
            model.registerShortcut()
            model.refreshCameras()
            while !Task.isCancelled {
                model.refreshSummary()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func links(_ items: [Destination]) -> some View {
        ForEach(items) { item in
            Label(LocalizedStringKey(item.rawValue), systemImage: item.icon).tag(item)
        }
    }

    private var status: some View {
        Button {
            workspace.destination = .live
        } label: {
            HStack {
                Circle().fill(model.isRunning ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(model.publishing ? "Stream on" : (model.isRunning ? "Tracking locally" : "Stream off"))
                Spacer()
                if model.isBypassed { Image(systemName: "arrow.turn.up.right").accessibilityLabel("Bypass on") }
            }.contentShape(Rectangle()).padding(12).background(.quaternary.opacity(0.4), in: InterfaceStyle.panel)
                .padding(8)
        }.buttonStyle(.plain).help(AppText.text(model.streamStatus))
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        if model.isRunning {
            ToolbarItem {
                Button("Stop camera", systemImage: "stop.circle") { Task { await model.stop() } }
                    .disabled(model.isChanging).help("Stop camera")
            }
        }
        ToolbarItem {
            Button("Open report", systemImage: "doc.badge.plus", action: workspace.loadReport)
                .disabled(workspace.reading).help("Open coverage or gaze report")
        }
        ToolbarItem {
            Button("Stream diagnostics", systemImage: "sidebar.right") { diagnostics.toggle() }
                .help("Show or hide stream diagnostics")
        }
    }

    @ViewBuilder private var detail: some View {
        switch workspace.destination {
        case .live, .settings:
            CameraControls(model: model, workspace: workspace, settings: workspace.destination == .settings)
        case .overview: Overview(model: model, workspace: workspace)
        case .record: WizardView(workspace: workspace, model: model, wizard: workspace.wizard)
        case .sessions: LibraryView(workspace: workspace, library: workspace.library, model: model)
        case .coverage:
            if let report = workspace.report {
                CoverageView(workspace: workspace, model: model, report: report).id(workspace.coverageID)
            } else {
                Reports(workspace: workspace, model: model)
            }
        case .accuracy: Reports(workspace: workspace, model: model)
        case .player, .detectors: AnalysisTools(workspace: workspace)
        }
    }
}
