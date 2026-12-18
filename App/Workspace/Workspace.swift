import SwiftUI
import UniformTypeIdentifiers

@Observable @MainActor
final class Workspace {
    var destination = Destination.overview
    var plan = SessionPlan()
    var report: SessionReport?
    var coverageID = UUID()
    var coverageStale = false
    var accuracy: AccuracyReport?
    let calibration = GazeCalibration()
    var failure: String?
    var reading = false
    var rehearsing = false
    let library = SessionLibrary()
    let player = PlayerModel()
    let wizard = RecordingWizard()

    func loadReport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a full coverage report or a tracker gaze report."
        guard !reading, panel.runModal() == .OK, let url = panel.url else { return }
        openReport(url)
    }

    func openReport(_ url: URL) {
        guard !reading else { return }
        reading = true
        Task {
            defer { reading = false }
            do {
                switch try await WorkspaceReport.read(url) {
                case .coverage(let data):
                    coverageID = UUID()
                    coverageStale = false
                    report = data
                    destination = .coverage
                case .accuracy(let data):
                    calibration.reportURL = nil
                    accuracy = data
                    destination = .accuracy
                }
            } catch {
                failure =
                    "Could not open \(url.lastPathComponent). Choose a full coverage or tracker gaze JSON file up to 32 MiB."
            }
        }
    }

    var recommendation: SessionReport.Suggestion? {
        report?.recommendation(on: GuidedCatalog.today, stale: coverageStale)
    }

    func prepare() {
        guard !wizard.busy else {
            destination = .record
            return
        }
        wizard.reset()
        if let next = recommendation {
            plan = SessionPlan(name: next.scenario, split: next.split, seed: next.seed, rounds: next.rounds)
        }
        destination = .record
    }

    func rehearse() {
        guard !rehearsing, !wizard.busy, let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--rehearse-scenario"] + plan.options
        process.terminationHandler = { process in
            Task { @MainActor in
                self.rehearsing = false
                if process.terminationStatus != 0 { self.failure = "Rehearsal stopped with an error." }
            }
        }
        do {
            rehearsing = true
            try process.run()
        } catch {
            rehearsing = false
            failure = error.localizedDescription
        }
    }
}

struct WorkspaceCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let workspace: Workspace

    var body: some Commands {
        SidebarCommands()
        CommandMenu("Navigate") {
            ForEach(Array(Destination.allCases.enumerated()), id: \.element) { index, destination in
                Button(destination.rawValue) {
                    workspace.destination = destination
                    openWindow(id: "main")
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
            Divider()
            Button("Open Local Player") { openWindow(id: "player") }
                .keyboardShortcut("p", modifiers: [.command, .shift])
        }
    }
}
