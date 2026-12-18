import Foundation
import Testing

struct GazeCalibrationTests {
    private func row(_ split: String, _ day: Int, _ scenario: String = "grid", camera: String = "one") -> LibrarySession
    {
        LibrarySession(
            id: URL(fileURLWithPath: "/data/gaze/\(split) \(day)", isDirectory: true),
            started: "2026-12-1\(day)T12:00:00", split: split, scenario: scenario, camera: camera, lighting: "desk",
            status: .complete, frames: 100, missing: 0, bytes: 1200, problem: nil)
    }

    @Test func independentDays() {
        let fit = row("train", 1)
        #expect(fit.canFit(instrument: false))
        #expect(!fit.canFit(instrument: true))
        #expect(row("evaluator", 2, "fine").canFit(instrument: true))
        #expect(!row("evaluator", 2, "fine").canFit(instrument: false))
        #expect(row("train", 2, "head").canFit(instrument: false))
        #expect(!row("test", 2).canEvaluate(fit))
        #expect(!row("validation", 2).canEvaluate(fit))
        #expect(!row("evaluator", 1).canEvaluate(fit))
        #expect(!row("evaluator", 2, camera: "other").canEvaluate(fit))
        #expect(row("evaluator", 2).canEvaluate(fit))
        var invalid = fit
        invalid.status = .invalid
        #expect(!invalid.canFit(instrument: false))
    }

    @Test func adaptiveIsolation() {
        var fit = row("train", 1)
        fit.position = "front"
        var match = row("train", 2)
        match.position = fit.position
        #expect(fit.matchesSetup(match))
        for split in ["test", "validation", "evaluator"] {
            var other = row(split, 3)
            other.position = fit.position
            #expect(!other.matchesSetup(fit))
        }
        var head = row("train", 3, "head")
        head.position = fit.position
        #expect(!head.matchesSetup(fit))
        match.distanceMM = 650
        #expect(!match.matchesSetup(fit))
        match.distanceMM = nil
        match.status = .invalid
        #expect(!match.matchesSetup(fit))
    }

    @Test func placementCompatibility() {
        var fit = row("train", 1)
        var check = row("evaluator", 2)
        fit.position = "side"
        check.position = fit.position
        fit.placement = CameraPlacement.Preset.left.placement(at: 600)
        #expect(!check.canEvaluate(fit))
        check.placement = CameraPlacement.Preset.right.placement(at: 600)
        #expect(!check.canEvaluate(fit))
        check.placement = fit.placement
        #expect(check.canEvaluate(fit))
        check.position = "other"
        #expect(!check.canEvaluate(fit))
    }

    @Test func distanceCompatibility() {
        var fit = row("train", 1)
        var check = row("evaluator", 2)
        #expect(check.canEvaluate(fit))
        fit.distanceMM = 500
        #expect(!check.canEvaluate(fit))
        check.distanceMM = 800
        #expect(!check.canEvaluate(fit))
        check.distanceMM = 500
        #expect(check.canEvaluate(fit))
        fit.distanceMM = nil
        #expect(!check.canEvaluate(fit))
    }

    @MainActor @Test func refreshSelection() {
        let fit = row("train", 1)
        let check = row("evaluator", 2)
        let model = GazeCalibration()
        model.fitURL = fit.id
        model.held = [check.id, row("validation", 2).id]
        model.synchronize([fit, check])
        #expect(model.held == [check.id])
        model.synchronize([check])
        #expect(model.fitURL == nil && model.held.isEmpty)
    }

    @Test func measuredGeometry() {
        var geometry = GazeGeometry()
        #expect(geometry.arguments == [])
        geometry.enabled = true
        #expect(geometry.arguments == nil)
        geometry.fields = ["500", "250", "610", "-1,5", "0", "64"]
        #expect(geometry.arguments == ["--geometry-mm", "500.0", "250.0", "610.0", "-1.5", "0.0", "64.0"])
        for value in ["0", "-1", "nan", "inf", ""] {
            geometry.fields[2] = value
            #expect(geometry.arguments == nil)
        }
    }

    static func profileArguments(_ item: SessionDetail) throws {
        let fit = item.row
        let eye = #"{"frames":6,"fixations":3,"positions":3,"matrix":[[1,0],[0,1],[0,0]]}"#
        let json = """
            {"version":1,"session":"\(item.metadata.sessionID)","day":"\(fit.day)","camera":"\(fit.camera)",
            "settle":0.3,"timing_margin_ms":10,"instrument":false,"right":\(eye),"left":\(eye),
            "coverage":{"frames":8,"eligible":4,"positions":4}}
            """
        let profile = item.folder.appendingPathComponent("example-map.json")
        try Data(json.utf8).write(to: profile)
        let next = LibrarySession(
            id: item.folder.appendingPathComponent("next"), started: "2099-01-02T12:00:00", split: "evaluator",
            scenario: "grid", camera: fit.camera, lighting: "", status: .complete, frames: 10, missing: 0, bytes: 10,
            problem: nil)
        let job = GazeCommand(
            training: item.folder, fit: fit, instrument: false,
            output: item.folder.appendingPathComponent("report.json"))
        let selected = GazeCalibration.Saved(url: profile, info: try GazeProfile.read(profile, fit: fit))
        let args = try job.arguments(host: item.folder, evaluation: [next], profile: selected, geometry: .init())
        let digest = try #require(selected.info.fileDigest)
        #expect(args.contains("--expected-hash") && args.contains(digest))
        #expect(throws: LocalFailure.self) {
            try job.arguments(host: item.folder, evaluation: [fit], profile: selected, geometry: .init())
        }
        try Data(json.replacing("0.3", with: "0.4").utf8).write(to: profile)
        #expect(try GazeProfile.read(profile, fit: fit).settle == 0.4)
        #expect(throws: LocalFailure.self) {
            try job.arguments(host: item.folder, evaluation: [next], profile: selected, geometry: .init())
        }
        #expect(args.contains("gaze") && args.contains(next.catalog.path))
        #expect(args.contains("--events"))
        #expect(args.contains("--stabilize") && args.contains("balanced"))
        #expect(args.contains("--profile") && args.contains(profile.path))
        #expect(args.contains("--timing-margin-ms") && args.contains("10.0"))
        try Data(json.replacing("[1,0]", with: "[1]").utf8).write(to: profile)
        #expect(throws: LocalFailure.self) { try GazeProfile.read(profile, fit: fit) }
    }

    @Test func offlineArguments() throws {
        let fit = row("train", 1)
        let path = URL(fileURLWithPath: "/local project/Training")
        let job = GazeCommand(
            training: path, fit: fit, instrument: false, output: URL(fileURLWithPath: "/data/result.json"))
        let host = URL(fileURLWithPath: "/path with spaces/Eyelevel")
        let args = try job.arguments(host: host, evaluation: [], profile: nil, geometry: .init())
        #expect(
            args.suffix(6) == ["calibrate", fit.catalog.path, "--host", host.path, "--output", "/data/result.json"])
        #expect(args.contains(path.path))
        #expect(args.contains("-I"))
        #expect(!args.contains("--record"))
        #expect(!args.contains("--stabilize"))
    }
}
