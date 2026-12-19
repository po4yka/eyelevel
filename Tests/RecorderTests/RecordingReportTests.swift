import Foundation
import Testing

@Suite("Guided recording report")
struct RecordingReportTests {
    @Test func fixationBoundaries() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1)
        var events = [TargetEvent]()
        let stops: [TargetEvent.Kind] = [.answered, .answered, .answered, .timeout, .interrupted]
        for (i, kind) in stops.enumerated() {
            let target = plan.steps[i].target
            let time = Double(i * 2 + 1)
            let answer: Orientation = target.orientation == .left ? .right : .left
            try events.append(TargetEvent(kind: .shown, hostSeconds: time, target: target).testPresentation())
            try events.append(
                TargetEvent(
                    kind: kind, hostSeconds: time + (i == 1 ? 0.2 : 1),
                    target: target, answer: kind == .answered ? (i == 2 ? answer : target.orientation) : nil
                ).testPresentation())
        }
        var scan = VisitScan(plan: plan, events: events)
        for time in [0.9, 1.1, 1.3, 1.7, 2, 3.1, 5.6, 7.7, 9.8] { scan.observe(time) }
        let visits = scan.finish()
        #expect(visits[0].frames == 3 && visits[0].eligible == 2)
        #expect(visits[1].correctAnswer && visits[1].eligible == 0)
        #expect(visits.prefix(6).map(\.outcome) == [.correct, .tooShort, .wrong, .timeout, .interrupted, .missing])
    }

    @Test func timedEdges() throws {
        let plan = try RecordingScenario.make(name: .eyelids, seed: 3, split: "train", rounds: 1)
        let target = plan.steps[0].target
        let events = try [
            TargetEvent(kind: .shown, hostSeconds: 1, target: target).testPresentation(),
            TargetEvent(kind: .completed, hostSeconds: 3, target: target).testPresentation(),
        ]
        var scan = VisitScan(plan: plan, events: events)
        scan.observe(1.01)
        var partial = scan
        scan.observe(2.99)
        #expect(scan.finish()[0].outcome == .completed)
        let visit = partial.finish()[0]
        #expect(visit.outcome == .truncated && visit.eligible == 0)
    }

    @Test func repeatSelection() throws {
        let setup = SessionPlan(name: .head, sourceSteps: [2, 20, 22, 44])
        let plan = try #require(try RecordingScenario.parse(["--scenario"] + setup.options))
        #expect(plan == setup.scenario)
        #expect(plan.steps.map(\.target.index) == [0, 1, 2, 3])
        #expect(plan.steps.map(\.block) == [1, 2, 2, 3])
        var scan = VisitScan(plan: plan, events: [])
        #expect(scan.finish().map(\.sourceIndex) == [2, 20, 22, 44])
        for indices in [[], [-1], [1, 1], [1, 0], [999]] {
            #expect(SessionPlan(name: .head, sourceSteps: indices).scenario == nil)
        }
    }

    @Test func repeatAfterDrop() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1, sourceSteps: [1, 4])
        func result(dropped: Int) -> RecordingReport {
            RecordingReport(
                version: 1, sessionID: UUID(), stream: "time/camera", started: "start", cameraKey: "key",
                scenario: plan, duration: 1, frames: 31, failed: 0, dropped: dropped, gaps: 0, changes: 0,
                longestInterval: 0.034, presentationP95MS: nil,
                visits: [
                    .init(sourceIndex: 1, outcome: .correct, correctAnswer: true, frames: 20, eligible: 10),
                    .init(sourceIndex: 4, outcome: .timeout, correctAnswer: false),
                ])
        }
        let good = result(dropped: 0)
        #expect(good.missing == [4] && good.fixations == 1 && good.eligibleFrames == 10)
        #expect(ChatCapture.Summary(good).recommendation == "repeat_missing")
        var paused = good
        paused.remainingSeconds = 17
        let summary = ChatCapture.Summary(paused)
        #expect(summary.recommendation == "resume" && summary.missing == [4] && summary.remainingSeconds == 17)
        let bad = result(dropped: 1)
        #expect(ChatCapture.Summary(bad).recommendation == "check_capture_and_repeat")
        #expect(bad.intact && !bad.usable && bad.missing == [1, 4])
        #expect(bad.correct == 1 && bad.fixations == 0 && bad.eligibleFrames == 0)
    }
}
