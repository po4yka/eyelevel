import CryptoKit
import Foundation
import Observation

struct GazeProfile: Decodable {
    struct Eye: Decodable {
        let frames, fixations, positions: Int
        let matrix: [[Double]]

        func valid(_ counts: Coverage, rows: Int) -> Bool {
            matrix.count == rows && matrix.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isFinite) }
                && positions >= 3 && positions <= fixations && fixations <= frames
                && frames <= counts.frames && fixations <= counts.eligible && positions <= counts.positions
        }
    }
    struct Coverage: Decodable {
        let frames, eligible, positions: Int
    }
    struct Head: Decodable {
        let low, high: [Double]
        var valid: Bool {
            low.count == 6 && high.count == 6 && zip(low, high).allSatisfy { $0.isFinite && $1.isFinite && $0 < $1 }
        }

        func contains(_ values: [Double]) -> Bool {
            valid && values.count == 6 && values.indices.allSatisfy { (low[$0]...high[$0]).contains(values[$0]) }
        }
    }
    let head: Head?
    private(set) var fileDigest: String?
    let version: Int
    let session, camera, day: String
    let instrument: Bool
    let settle, timingMarginMs: Double
    let right, left: Eye
    let coverage: Coverage

    static func read(_ url: URL, fit: LibrarySession) throws -> Self {
        let parent = url.deletingLastPathComponent()
        guard url.isFileURL, parent.pathComponents.contains("data"),
            try RecordingLimits.directory(parent.path).path == parent.path
        else {
            throw LocalFailure("Select a local profile under data without symbolic links.")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try CameraMetadata.readFile(url)
        var info = try decoder.decode(Self.self, from: data)
        info.fileDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let detail = try SessionDetail.load(fit.id)
        let motion = fit.scenario == "head"
        let rows = motion ? 9 : 3
        guard info.version == (motion ? 2 : 1), motion ? info.head?.valid == true : info.head == nil,
            info.day == fit.day, info.camera == fit.camera,
            UUID(uuidString: info.session) == detail.metadata.sessionID,
            fit.canFit(instrument: info.instrument),
            info.settle >= 0, info.settle < 5, info.timingMarginMs >= 0,
            info.timingMarginMs < (5 - info.settle) * 500,
            info.left.valid(info.coverage, rows: rows), info.right.valid(info.coverage, rows: rows)
        else { throw LocalFailure("Select the profile for this calibration recording.") }
        return info
    }
}

extension LibrarySession {
    var day: String { String(started.prefix(10)) }

    func canFit(instrument: Bool) -> Bool {
        guard status != .invalid else { return false }
        if instrument { return split == "evaluator" && scenario == "fine" }
        return split == "train" && ["pilot", "grid", "fixations", "head"].contains(scenario)
    }

    func canEvaluate(_ fit: Self) -> Bool {
        status != .invalid && split == "evaluator" && day != fit.day && camera == fit.camera && id != fit.id
            && position == fit.position && placement == fit.placement && distanceMM == fit.distanceMM
    }

    var catalog: URL { id.appendingPathComponent("catalog.json") }
}

struct GazeGeometry {
    var enabled = false
    var fields = Array(repeating: "", count: 6)
    static let names = [
        "Display width", "Display height", "Eye distance to screen", "Eye midpoint X", "Eye midpoint Y",
        "Pupil distance",
    ]

    var arguments: [String]? {
        guard enabled else { return [] }
        let values = fields.compactMap { Double($0.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")) }
        guard values.count == 6, values.allSatisfy(\.isFinite), [0, 1, 2, 5].allSatisfy({ values[$0] > 0 }) else {
            return nil
        }
        return ["--geometry-mm"] + values.map { String($0) }
    }
}

struct GazeCommand {
    let training: URL
    let fit: LibrarySession
    let instrument: Bool
    let output: URL
    var smoothing: GazeStabilizer.Mode = .balanced

    var python: URL { training.appendingPathComponent(".venv/bin/python") }

    var prefix: [String] {
        let launch = """
            import signal,sys
            sys.path.insert(0,sys.argv.pop(1))
            signal.signal(signal.SIGTERM, lambda *_: sys.exit(130))
            from eyelevel_data.tracker_eval import main
            main()
            """
        return ["-I", "-B", "-c", launch, training.path]
    }

    func arguments(host: URL, evaluation: [LibrarySession], profile: GazeCalibration.Saved?, geometry: GazeGeometry)
        throws -> [String]
    {
        guard fit.canFit(instrument: instrument) else { throw LocalFailure("Choose a valid calibration recording.") }
        var args = prefix
        if let profile {
            guard !evaluation.isEmpty, evaluation.allSatisfy({ $0.canEvaluate(fit) }),
                Set(evaluation.map(\.id)).count == evaluation.count,
                let dimensions = geometry.arguments
            else {
                throw LocalFailure("Check evaluation days, camera and measured geometry.")
            }
            let saved = profile.info
            guard let digest = saved.fileDigest, saved.instrument == instrument,
                try GazeProfile.read(profile.url, fit: fit).fileDigest == digest
            else { throw LocalFailure("The selected gaze profile changed. Select it again.") }
            args += ["gaze", fit.catalog.path] + evaluation.map { $0.catalog.path }
            if !instrument {
                args.append("--events")
                if smoothing != .off { args += ["--stabilize", smoothing.rawValue] }
            }
            args +=
                [
                    "--profile", profile.url.path, "--expected-hash", digest,
                    "--settle", String(saved.settle), "--timing-margin-ms",
                    String(saved.timingMarginMs),
                ] + dimensions
        } else {
            args += ["calibrate", fit.catalog.path]
        }
        if instrument { args.append("--instrument") }
        return args + ["--host", host.path, "--output", output.path]
    }
}

@MainActor @Observable
final class GazeCalibration {
    struct Saved {
        let url: URL
        let info: GazeProfile
    }

    var presented = false
    var training: URL?
    var instrument = false
    var fitURL: URL?
    var held = Set<URL>()
    var geometry = GazeGeometry()
    var smoothing: GazeStabilizer.Mode = .balanced
    var adaptive = [GazeCatalog.Entry]()
    var saved: Saved?
    var reportURL: URL?
    var problem: String?
    private(set) var busy = false
    private(set) var cancelling = false
    @ObservationIgnored private var process: Process?

    func synchronize(_ rows: [LibrarySession]) {
        guard !busy, let fitURL else { return }
        guard let fit = rows.first(where: { $0.id == fitURL && $0.canFit(instrument: instrument) }) else {
            reset()
            return
        }
        if adaptive.contains(where: { entry in
            !rows.contains { $0.id == entry.fit.id && $0.matchesSetup(entry.fit) }
        }) {
            reset()
            return
        }
        held.formIntersection(rows.filter { $0.canEvaluate(fit) }.map(\.id))
    }

    func resume(_ report: RecordingReport, folder: URL) {
        let session = URL(fileURLWithPath: folder.path, isDirectory: true)
        if report.scenario.split == "evaluator", let saved, saved.info.camera == report.cameraKey,
            !report.started.hasPrefix(saved.info.day)
        {
            held.insert(session)
        } else {
            reset()
            instrument = report.scenario.name == .fine
            fitURL = session
        }
        presented = true
    }

    func reset() {
        guard !busy else { return }
        fitURL = nil
        held = []
        adaptive = []
        saved = nil
        reportURL = nil
        problem = nil
        geometry = GazeGeometry()
    }

    func restore(_ url: URL, fit: LibrarySession) {
        do {
            let info = try GazeProfile.read(url, fit: fit)
            guard info.instrument == instrument else { throw LocalFailure("Profile mode mismatch.") }
            adaptive = []
            saved = Saved(url: url, info: info)
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    func cancel() {
        guard let process, process.isRunning, !cancelling else { return }
        cancelling = true
        process.terminate()
    }

    func start(root: URL, fit: LibrarySession, rows: [LibrarySession], completed: @escaping (AccuracyReport) -> Void) {
        guard !busy, let training, let host = Bundle.main.executableURL else { return }
        let evaluation = rows.filter { held.contains($0.id) }
        guard evaluation.count == held.count, fitURL == fit.id else {
            problem = "The library changed. Select the sessions again."
            return
        }
        let prefix = saved == nil ? "gaze-map" : "accuracy"
        let output = root.appendingPathComponent("\(prefix)-\(UUID().uuidString).json")
        let job = GazeCommand(
            training: training, fit: fit, instrument: instrument, output: output, smoothing: smoothing)
        problem = nil
        busy = true
        Task {
            defer {
                process = nil
                cancelling = false
                busy = false
            }
            do {
                let args = try job.arguments(
                    host: host, evaluation: evaluation, profile: saved, geometry: geometry)
                try await run(job, args)
                if saved == nil {
                    restore(output, fit: fit)
                } else {
                    guard case .accuracy(let report) = try await WorkspaceReport.read(output) else {
                        throw LocalFailure("Missing gaze report.")
                    }
                    try await ScreenReport.remember(report, output: output, sessions: evaluation)
                    reportURL = output
                    completed(report)
                }
            } catch { problem = error.localizedDescription }
        }
    }

    func livePlan(fit: LibrarySession) async throws -> LiveGazePlan {
        guard !busy, let training, let saved, !saved.info.instrument,
            fit.id == fitURL, fit.canFit(instrument: false)
        else {
            throw LocalFailure("Select a personal gaze profile and the trusted Training folder.")
        }
        busy = true
        defer {
            process = nil
            cancelling = false
            busy = false
        }
        let entries = adaptive
        var plan = try await verifiedPlan(training: training, fit: fit, saved: saved)
        for entry in entries {
            try Task.checkCancellation()
            if entry.id != saved.url {
                _ = try await verifiedPlan(training: training, fit: entry.fit, saved: entry.saved)
            }
            let candidate = try await Task.detached { try GazeCatalog.candidate(entry) }.value
            plan.candidates.append(candidate)
        }
        return plan
    }

    private func verifiedPlan(training: URL, fit: LibrarySession, saved: Saved) async throws -> LiveGazePlan {
        guard let digest = saved.info.fileDigest else { throw LocalFailure("Missing profile digest.") }
        let job = GazeCommand(training: training, fit: fit, instrument: false, output: saved.url)
        let args =
            job.prefix + [
                "verify-map", fit.catalog.path, "--profile", saved.url.path, "--expected-hash", digest,
                "--settle", String(saved.info.settle), "--timing-margin-ms", String(saved.info.timingMarginMs),
            ]
        try await run(job, args)
        return try await Task.detached {
            let detail = try SessionDetail.load(fit.id)
            let header = try TargetLog.read(directory: detail.stream.deletingLastPathComponent()).session
            return try LiveGazePlan(profile: saved.info, metadata: detail.metadata, display: header)
        }.value
    }

    private func run(_ job: GazeCommand, _ args: [String]) async throws {
        guard FileManager.default.isExecutableFile(atPath: job.python.path),
            FileManager.default.fileExists(
                atPath: job.training.appendingPathComponent("eyelevel_data/tracker_eval.py").path)
        else { throw LocalFailure("Choose Eyelevel’s Training folder after running uv sync --project Training.") }
        let worker = Process()
        worker.executableURL = job.python
        worker.arguments = args
        worker.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        worker.standardError = errors
        try worker.run()
        process = worker
        let message = await Task.detached {
            let handle = errors.fileHandleForReading
            var tail = Data()
            while let chunk = try? handle.read(upToCount: 4096), !chunk.isEmpty {
                tail.append(chunk)
                tail = tail.suffix(8192)
            }
            worker.waitUntilExit()
            return String(data: tail, encoding: .utf8)?.split(separator: "\n").last.map(String.init)
        }.value
        guard worker.terminationStatus == 0 else {
            if cancelling { throw LocalFailure("Cancelled. The previous results are unchanged.") }
            throw LocalFailure(message ?? "Calibration failed. Check the Training environment and the session.")
        }
    }
}
