import SwiftUI
import Testing

@Suite("Guided single-camera recordings")
struct RecordingScenarioTests {
    @Test func reproduciblePlans() throws {
        for name in RecordingScenario.Name.allCases {
            let plan = try RecordingScenario.make(name: name, seed: .max, split: name.splits[0], rounds: 10)
            try plan.validate()
            #expect(plan.steps.map(\.target.index) == Array(plan.steps.indices))
            #expect(try JSONEncoder().encode(plan).count < 130000)
        }
        let plan = try RecordingScenario.make(name: .head, seed: .max, split: "train", rounds: 1)
        #expect(plan.steps.count == 45)
        #expect(plan.steps[0].target == FixationTarget(index: 0, x: 0.05, y: 0.95, orientation: .down))
        for block in 1...5 {
            let positions = plan.steps.filter { $0.block == block }.map { [$0.target.x, $0.target.y] }
            #expect(Set(positions).count == 9)
        }
        let options = ["--scenario", "fine", "--split", "evaluator"]
        #expect(try RecordingScenario.parse(options)?.steps.count == 18)
        for args in [
            options + ["--targets", "10"], options + ["--rounds", "11"], options + ["--seed", "-1"],
            ["--scenario", "fine", "--split", "train"], ["--scenario", "free", "--split", "evaluator"],
        ] {
            #expect(throws: RecorderError.self) { try RecordingScenario.parse(args) }
        }
    }

    @Test func blockPause() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 9, split: "train", rounds: 2)
        var session = FixationSession(targets: [], start: 0, scenario: plan)
        #expect(session.tick(at: 8) == nil)
        session.resume(at: 8)
        #expect(session.tick(at: 8.6) == nil)
        let result = session.tick(at: 9)
        let event = try #require(result)
        session.pauseAfterStep()
        #expect(session.prompt == nil)
        #expect(session.answer(event.target.orientation, at: 10)?.isCorrect == true)
        #expect(session.tick(at: 30) == nil)
        #expect(session.prompt == plan.steps[1])
        session.resume(at: 31)
        #expect(session.tick(at: 32)?.target.index == 1)
        #expect(session.interrupt(at: 33)?.kind == .interrupted)
    }

    @Test func answerReminder() throws {
        for split in RecordingScenario.Name.pilot.splits {
            let plan = try RecordingScenario.make(name: .pilot, seed: 7, split: split, rounds: 1)
            var session = FixationSession(targets: [], start: 0, scenario: plan)
            session.resume(at: 0)
            let first = session.tick(at: 1)
            let show = try #require(first)
            session.presented(show, at: 1.1)
            #expect(session.symbol?.directional == true)
            let removal = session.tick(at: 7)
            let timeout = try #require(removal)
            #expect(timeout.kind == .timeout && session.symbol == nil)
            session.presented(timeout, at: 7.1)
            #expect(session.needsAnswerReminder == (split == "train"))
            if split == "train" {
                #expect(session.tick(at: 8) == nil && session.prompt == plan.steps[1])
                session.resume(at: 9)
                #expect(!session.needsAnswerReminder)
            }
            #expect(session.tick(at: 10)?.target.index == 1)
        }
    }

    @Test func eyelidDot() throws {
        let plan = try RecordingScenario.make(name: .eyelids, seed: 1, split: "train", rounds: 1)
        var session = FixationSession(targets: [], start: 0, scenario: plan)
        session.resume(at: 0)
        #expect(session.tick(at: 1)?.kind == .shown)
        #expect(session.symbol?.directional == false)
        #expect(session.answer(.up, at: 1.5) == nil)
    }

    @Test func timedInstructions() throws {
        let plan = try RecordingScenario.make(name: .camera, seed: 1, split: "train", rounds: 1)
        var session = FixationSession(targets: [], start: 0, scenario: plan)
        session.resume(at: 0)
        let result = session.tick(at: 1)
        let start = try #require(result)
        session.presented(start, at: 1.1)
        #expect(session.symbol == nil)
        #expect(session.answer(.up, at: 2) == nil)
        #expect(session.tick(at: 21) == nil)
        #expect(session.tick(at: 21.1)?.kind == .completed)
        #expect(session.tick(at: 30) == nil)
        #expect(session.prompt?.task == .speak)
    }

    @Test func scenarioLog() throws {
        let plan = try RecordingScenario.make(name: .eyelids, seed: 1, split: "train", rounds: 10)
        let header = TargetSession(
            sessionID: UUID(), scenario: plan, displayName: "Display", widthPoints: 100, heightPoints: 100,
            topInsetPoints: 0, widthPixels: 100, heightPixels: 100, widthMillimeters: 100, heightMillimeters: 100,
            symbolPoints: 28, captureTimestampsOnHostClock: true)
        for time in [3.9, 4.0] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let log = try TargetLog(directory: directory, session: header)
            let target = plan.steps[0].target
            try log.append(TargetEvent(kind: .shown, hostSeconds: 1, target: target).testPresentation())
            try log.append(TargetEvent(kind: .completed, hostSeconds: time, target: target).testPresentation())
            try log.close()
            if time < 4 {
                #expect(throws: RecorderError.self) { try TargetLog.read(directory: directory) }
            } else {
                #expect(try TargetLog.read(directory: directory).session == header)
            }
        }
    }

    @Test @MainActor func focusPrompt() throws {
        _ = NSApplication.shared
        let view = FixationView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.install(CALayer())
        view.setFocusPrompt(true)
        #expect(!view.guide.isHidden && view.bounds.contains(view.guide.frame))
        #expect(view.guide.rootView.prompt == nil)
        view.setFocusPrompt(false)
        #expect(view.guide.isHidden)
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1)
        let step = try #require(plan.steps.first)
        view.prompt(step, plan: plan, recording: false)
        view.setFocusPrompt(false)
        #expect(!view.guide.isHidden && view.guide.rootView.prompt?.step == step)
    }

    @Test @MainActor func guideLayout() throws {
        _ = NSApplication.shared
        let view = FixationView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.install(CALayer())
        for name in RecordingScenario.Name.allCases {
            let plan = try RecordingScenario.make(name: name, seed: 7, split: name.splits[0], rounds: 1)
            for step in plan.steps {
                view.prompt(step, plan: plan, recording: false)
                #expect(view.bounds.contains(view.guide.frame))
                #expect(view.guide.frame.height > 120)
                if step.target.index == 0 {
                    let content = view.guide.rootView.frame(width: 800, height: 600)
                    let image = try #require(ImageRenderer(content: content).cgImage)
                    #expect(image.width == 800 && image.height == 600)
                }
                #expect(view.guide.rootView.prompt?.step == step)
            }
        }
    }
}
