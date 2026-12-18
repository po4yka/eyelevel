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
                    plan: plan, cameraID: "camera", format: "1280x720:1", customSeconds: String(plan.suggestedSeconds))
                let arguments = setup.launch(folder: FileManager.default.temporaryDirectory, day: GuidedCatalog.today)
                let recording = try RecordingScenario.parse(arguments)
                #expect(recording == rehearsal)
                #expect(Double(plan.suggestedSeconds) > (rehearsal?.minimumSeconds ?? .infinity))
                #expect(!plan.options.contains("--record"))
            }
        }
    }

    private func coverageDocument() throws -> String {
        let plan = try RecordingScenario.make(name: .grid, seed: 2, split: "train", rounds: 1)
        let cells = plan.steps.map { step in
            let n = step.target.index == 0 ? 1 : 0
            let days = n == 1 ? #""2026-12-17""# : ""
            return """
                {"task":"fixate","pose":"level","target":[\(step.target.x),\(step.target.y)],
                "visits":\(n),"required_visits":1,"frames":\(n),"seconds":0,"sessions":\(n),"days":[\(days)],
                "missing_visits":\(1-n),"missing_days":\(1-n)}
                """
        }.joined(separator: ",")
        let action = """
            {"scenario":"grid","split":"train","seed":2,"rounds":1,"missing_cells":24,"suggested_seconds":173,"can_record_today":true}
            """
        return """
            {"required_cells":25,"covered_cells":1,"day":"2026-12-17",
            "sessions":[{"session":"s","split":"train","day":"2026-12-17","scenario":"grid","frames":30,"excluded":[]}],
            "setups":[{"groups":[{"split":"train","scenario":"grid","visits":1,"days":1,
            "covered_cells":1,"missing_cells":24,"cells":[\(cells)]}]}],"actions":[\(action)],"next":\(action)}
            """
    }

    @Test func spatialCoverage() async throws {
        let setup = """
            "setup":"desk","camera":"key","position":"top","distance_mm":620,"mode":"hd","zoom":"fixed",
            "calibrated":false,"screen_measured":false,
            "placement":{"source":"measured","x":0,"y":160,"z":12,"yaw":0,"pitch":-15,"roll":1},
            """
        let json = try coverageDocument()
            .replacingOccurrences(of: #""groups":["#, with: setup + #""groups":["#)
            .replacingOccurrences(of: #""seed":2"#, with: #""setup":"desk","camera":"key","seed":2"#)
        guard case .coverage(let report) = try await read(json) else {
            Issue.record("Expected coverage")
            return
        }
        let config = try #require(report.setups.first?.configuration)
        #expect(config.placement?.source == .measured)
        #expect(config.distanceMm == 620 && config.placement?.pitch == -15)
        await MainActor.run {
            let wizard = RecordingWizard()
            wizard.restoreCoverage(config)
            #expect(wizard.setup.placement == config.placement && wizard.setup.position == "top")
            #expect(wizard.setup.zoom == "fixed" && wizard.setup.distance == "620.0")
        }
        await #expect(throws: (any Error).self) {
            try await read(json.replacingOccurrences(of: #""pitch":-15"#, with: #""pitch":91"#))
        }
    }

    @Test func coverageImport() async throws {
        let json = try coverageDocument()
        guard case .coverage(let report) = try await read(json) else {
            Issue.record("Expected coverage")
            return
        }
        #expect(report.sessions.first?.frames == 30)
        #expect(report.next?.seed == 2)
        let group = report.setups[0].groups[0]
        await MainActor.run {
            let book = ReportBook.coverage(report.setups[0], group: group)
            #expect(book.pages.first?.figure != nil)
            #expect(book.pages.dropFirst().flatMap(\.rows).count == 25)
        }
        let next = try #require(report.next)
        #expect(report.recommendation(on: report.day, stale: false) == next)
        #expect(report.recommendation(on: report.day, stale: true) == nil)
        #expect(report.recommendation(on: "2026-12-18", stale: false) == nil)
        #expect(group.firstGap == 1)
        #expect(try group.missingPlan(next, on: report.day).sourceSteps == Array(1...24))
        for invalid in [
            json.replacing("25", with: "0"), json.replacing("grid", with: "fine"), "{}",
            json.replacing("level", with: "right"), json.replacing("24", with: "23"),
        ] {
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
