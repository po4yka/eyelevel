import Foundation
import Testing

@Suite("Main window navigation and local reports")
struct WorkspaceTests {
    @Test func navigationOrder() {
        #expect(
            Destination.allCases == [
                .overview, .live, .record, .sessions, .coverage, .player, .detectors, .accuracy, .settings,
            ])
        #expect(Set(Destination.allCases.map(\.id)).count == 9)
    }

    @Test func planHandoff() throws {
        for name in RecordingScenario.Name.allCases {
            for split in name.splits {
                let plan = SessionPlan(name: name, split: split, seed: .max, rounds: 2)
                let flag = "--rehearse-scenario"
                let rehearsal = try RecordingScenario.parse([flag] + plan.options, flag: flag)
                #expect(rehearsal == plan.scenario)
                let setup = RecordingSetup(
                    plan: plan, cameraID: "camera", format: "1280x720:1", seconds: String(plan.suggestedSeconds))
                let arguments = setup.launch(folder: FileManager.default.temporaryDirectory, day: GuidedCatalog.today)
                let recording = try RecordingScenario.parse(arguments)
                #expect(recording == rehearsal)
                #expect(Double(plan.suggestedSeconds) > (rehearsal?.minimumSeconds ?? .infinity))
                #expect(!plan.options.contains("--record"))
            }
        }
    }

    @Test func coverageImport() async throws {
        let json = """
            {"required_cells":25,"covered_cells":1,"day":"2026-12-17",
            "sessions":[{"session":"s","split":"train","day":"2026-12-17","scenario":"grid","frames":30,"excluded":[]}],
            "next":{"scenario":"grid","split":"train","seed":2,"rounds":1,"suggested_seconds":173,"can_record_today":true}}
            """
        guard case .coverage(let report) = try await read(json) else {
            Issue.record("Expected coverage")
            return
        }
        #expect(report.sessions.first?.frames == 30)
        #expect(report.next?.seed == 2)
        for invalid in [json.replacing("25", with: "0"), json.replacing("grid", with: "fine"), "{}"] {
            await #expect(throws: (any Error).self) { try await read(invalid) }
        }
    }

    @Test func missingAngles() async throws {
        let json = """
            {"instrument":false,"pooled":{"eligible_frames":6,
            "right":{"frames":4},"left":{"frames":3},"binocular":{"frames":2,
            "screen_px":{"median":32,"p95":50},"direction_deg":null}}}
            """
        guard case .accuracy(let report) = try await read(json) else {
            Issue.record("Expected tracker results")
            return
        }
        #expect(report.pooled.binocular.directionDeg == nil)
        #expect(report.pooled.binocular.screenPx?.p95 == 50)
        await #expect(throws: (any Error).self) { try await read(json.replacing(":6", with: ":1")) }
    }

    private func read(_ json: String) async throws -> WorkspaceReport {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await WorkspaceReport.read(url)
    }
}
