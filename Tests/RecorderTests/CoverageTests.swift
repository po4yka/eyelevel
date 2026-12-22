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
                target: step.task.showsTarget ? [step.target.x, step.target.y] : nil,
                visits: covered ? 3 : 0, requiredVisits: 3, missingVisits: covered ? 0 : 3,
                missingDays: covered ? 0 : 2, frames: covered ? 120 : 0, sessions: covered ? 2 : 0,
                seconds: covered ? 4 : 0, days: covered ? ["2026-12-15", "2026-12-16"] : [], quality: nil)
        }
        let group = CoverageGroup(
            scenario: name, split: split, visits: 3, days: 2,
            coveredCells: cells.count - 1, missingCells: 1, lighting: "desk", cells: cells)
        try group.validate()
        #expect(group.targetRounds(on: "2026-12-17") == 2)
        let action = SessionReport.Suggestion(
            scenario: name, split: split, seed: 42, rounds: 2,
            suggestedSeconds: 500, canRecordToday: true, lighting: "desk", camera: nil, setup: nil, missingCells: 1)
        let repeatPlan = try group.missingPlan(action, on: "2026-12-17")
        let recorded = try #require(try RecordingScenario.parse(["--scenario"] + repeatPlan.options))
        #expect(recorded.steps.count == 2)
        #expect(recorded.steps.allSatisfy(cells[0].matches))
        #expect(recorded.split == split)
    }

    @Test func mixedDayQuota() throws {
        let plan = try RecordingScenario.make(name: .grid, seed: 1, split: "train", rounds: 1)
        let today = "2026-12-17"
        let cells = plan.steps.enumerated().map { index, step in
            let count = index == 0 ? 0 : 2
            return CoverageCell(
                task: step.task.rawValue, pose: step.pose.rawValue, target: [step.target.x, step.target.y],
                visits: count, requiredVisits: 2, missingVisits: 2 - count, missingDays: count == 0 ? 2 : 1,
                frames: count, sessions: count, seconds: 0, days: count == 0 ? [] : [today], quality: nil)
        }
        let group = CoverageGroup(
            scenario: .grid, split: "train", visits: 2, days: 2, coveredCells: 0,
            missingCells: cells.count, lighting: nil, cells: cells)
        try group.validate()
        let action = SessionReport.Suggestion(
            scenario: .grid, split: "train", seed: 1, rounds: 1,
            suggestedSeconds: 500, canRecordToday: true, lighting: nil, camera: nil, setup: nil,
            missingCells: cells.count)
        #expect(try group.missingPlan(action, on: today).sourceSteps == [0])
        #expect(try group.missingPlan(action, on: "2026-12-18").sourceSteps?.count == cells.count)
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
        #expect(group.targetRounds(on: "2026-12-15") == 0)
        #expect(group.targetRounds(on: "2026-12-16") == 1)
    }
}
