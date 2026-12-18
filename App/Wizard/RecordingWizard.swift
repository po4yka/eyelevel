import AVFoundation
import SwiftUI

@MainActor @Observable
final class RecordingWizard {
    enum Stage { case scenario, setup, preview, stopping, recording, finished }
    private(set) var stage = Stage.scenario
    var setup = RecordingSetup(plan: SessionPlan(), cameraID: "", format: "")
    private enum Draft { case empty, scenario, configured }
    private var draft = Draft.empty
    var hasDraft: Bool { draft != .empty }
    var hasConfiguration: Bool { draft == .configured }

    func editPlan(_ plan: SessionPlan) {
        guard stage == .scenario else { return }
        setup.plan = plan
        if draft == .empty { draft = .scenario }
    }
    private(set) var frame: PreviewFrame?
    private(set) var folder: URL?
    private(set) var saved = false
    private(set) var report: RecordingReport?
    var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var requested = false

    var busy: Bool { stage == .preview || stage == .stopping || stage == .recording }
    var formats: [String] {
        guard !setup.cameraID.isEmpty, let device = AVCaptureDevice(uniqueID: setup.cameraID) else { return [] }
        return device.formats.enumerated().compactMap { index, item in
            CaptureMode.available(item).map { "\($0.rawValue):\(index)" }
        }
    }

    var defaultFormat: String {
        let choices = formats
        return choices.first { $0.hasPrefix(CaptureSize.hd.rawValue + ":") } ?? choices.first ?? ""
    }

    func continueSetup(cameraID: String, next: SessionReport.Suggestion?) {
        guard stage == .scenario else { return }
        if hasConfiguration {
            problem = nil
            stage = .setup
        } else {
            configure(setup.plan, cameraID: cameraID, next: next)
        }
    }

    func configure(_ plan: SessionPlan, cameraID: String, next: SessionReport.Suggestion?) {
        guard !busy else { return }
        clearResult()
        setup = RecordingSetup(plan: plan, cameraID: cameraID, format: "", root: setup.root)
        setup.format = defaultFormat
        if next?.scenario == plan.name { setup.lighting = next?.lighting ?? "" }
        draft = .configured
        stage = .setup
    }

    func back() {
        guard stage == .setup else { return }
        problem = nil
        stage = .scenario
    }

    func newSession(resetPlan: Bool = false) {
        guard !busy else { return }
        clearResult()
        var plan = resetPlan ? SessionPlan() : setup.plan
        plan.sourceSteps = nil
        setup = RecordingSetup(plan: plan, cameraID: "", format: "", root: setup.root)
        draft = .empty
        stage = .scenario
    }

    private func clearResult() {
        problem = nil
        report = nil
        folder = nil
        saved = false
        requested = false
    }

    func repeatMissing() {
        guard stage == .finished, let report, !report.missing.isEmpty else { return }
        setup.prepareRepeat(report.missing)
        clearResult()
        draft = .configured
        stage = .setup
    }

    func preview() {
        guard stage == .setup, !setup.cameraID.isEmpty, formats.contains(setup.format) else { return }
        if (setup.recordScreen || setup.systemAudio) && !CGPreflightScreenCaptureAccess()
            && !CGRequestScreenCaptureAccess()
        {
            problem =
                "Allow Screen Recording in System Settings, then reopen Eyelevel or turn off display and system audio."
            return
        }
        problem = nil
        stage = .preview
        requested = false
        let selection = setup
        task = Task {
            var prepared: RecordingSetup?
            do {
                let (configuration, settings) = try await selection.preparePreview()
                try Task.checkCancellation()
                prepared = configuration
                try await CameraPreview.run(configuration, settings: settings) { frame in
                    if self.stage == .preview { self.frame = frame }
                }
            } catch is CancellationError {
                // Both Back and Start must wait for the capture queue to drain.
            } catch {
                problem = error.localizedDescription
                requested = false
            }
            frame = nil
            task = nil
            if requested, let prepared {
                await launch(prepared)
            } else {
                stage = .setup
            }
        }
    }

    func leave() {
        guard stage == .preview || stage == .stopping else { return }
        requested = false
        stop()
    }

    func confirm() {
        guard stage == .preview, let frame, frame.canStart(at: hostSeconds()) else {
            problem = "Wait for a fresh preview with all required checks passed."
            return
        }
        problem = nil
        requested = true
        stop()
    }

    private func stop() {
        stage = .stopping
        frame = nil
        task?.cancel()
    }

    private func launch(_ configuration: RecordingSetup) async {
        do {
            let day = GuidedCatalog.today
            let destination = try await Task.detached { try configuration.prepareFolder() }.value
            guard requested, let executable = Bundle.main.executableURL else {
                stage = .setup
                return
            }
            guard formats.contains(configuration.format) else {
                throw LocalFailure("Camera disconnected. Select it again.")
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = configuration.launch(folder: destination, day: day)
            let output = Pipe()
            process.standardOutput = output
            folder = destination
            stage = .recording
            saved = false
            report = nil
            try process.run()
            let result = await Task.detached {
                let data = try? output.fileHandleForReading.readToEnd()
                process.waitUntilExit()
                return (process.terminationStatus, String(data: data ?? Data(), encoding: .utf8) ?? "")
            }.value
            let catalog = destination.appendingPathComponent("catalog.json")
            saved = result.0 == 0 && FileManager.default.fileExists(atPath: catalog.path)
            await loadReport(destination, configuration: configuration)
            if !saved {
                problem =
                    result.1.split(separator: "\n").last(where: { $0.hasPrefix("FAIL:") }).map(String.init)
                    ?? "Recording or verification failed. Keep this folder separate and repeat the session."
            }
            draft = .empty
            stage = .finished
        } catch {
            stage = .setup
            problem = error.localizedDescription
        }
    }

    private func loadReport(_ destination: URL, configuration: RecordingSetup) async {
        if let plan = configuration.plan.scenario {
            do {
                report = try await Task.detached {
                    try RecordingReport.read(destination, plan: plan, cameraID: configuration.cameraID)
                }.value
            } catch {
                problem = "Could not read the recording report. " + error.localizedDescription
            }
        }
    }
}
