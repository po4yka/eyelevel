import Foundation
import Testing

@Suite("Coverage visualization and repeat plans")
struct CoverageTests {
    @Test(arguments: RecordingScenario.Name.allCases)
    func allScenarios(_ name: RecordingScenario.Name) throws {
        let split = name.splits[0]
        let plan = try RecordingScenario.make(name: name, seed: 12, split: split, rounds: 1)
        let cells = plan.steps.map { step in
            let covered = step.target.index != 0
            return CoverageCell(
                task: step.task.rawValue, pose: step.pose.rawValue,
                target: step.task.showsRing ? [step.target.x, step.target.y] : nil,
                visits: covered ? 3 : 0, requiredVisits: 3, missingVisits: covered ? 0 : 3,
                missingDays: covered ? 0 : 2, frames: covered ? 120 : 0, sessions: covered ? 2 : 0,
                seconds: covered ? 4 : 0, days: covered ? ["2026-12-15", "2026-12-16"] : [], quality: nil)
        }
        let group = CoverageGroup(
            scenario: name, split: split, visits: 3, days: 2,
            coveredCells: cells.count - 1, missingCells: 1, lighting: "desk", cells: cells)
        try group.validate()
        #expect(group.targetRounds == 2)
        let action = SessionReport.Suggestion(
            scenario: name, split: split, seed: 42, rounds: 2,
            suggestedSeconds: 500, canRecordToday: true, lighting: "desk", camera: nil, setup: nil, missingCells: 1)
        let repeatPlan = try group.missingPlan(action)
        let recorded = try #require(try RecordingScenario.parse(["--scenario"] + repeatPlan.options))
        #expect(recorded.steps.count == 2)
        #expect(recorded.steps.allSatisfy(cells[0].matches))
        #expect(recorded.split == split)
    }

    @Test func distinctDays() throws {
        let cell = CoverageCell(
            task: "free", pose: "natural", target: nil,
            visits: 3, requiredVisits: 2, missingVisits: 0, missingDays: 1, frames: 300,
            sessions: 2, seconds: 9, days: ["2026-12-15"], quality: nil)
        let group = CoverageGroup(
            scenario: .free, split: "test", visits: 2, days: 2, coveredCells: 0,
            missingCells: 1, lighting: nil, cells: [cell])
        try group.validate()
        #expect(cell.status == .partial)
        #expect(group.targetRounds == 1)
    }
}
