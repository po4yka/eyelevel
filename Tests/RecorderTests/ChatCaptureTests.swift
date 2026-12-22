import Foundation
import Testing

struct ChatCaptureTests {
    @Test func missingReportReturnsFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1)
        let result: Result<Bool, Error> = await withCheckedContinuation { completion in
            DispatchQueue.main.async {
                ChatCapture(folder: root).finish(plan: plan, key: "camera") { completion.resume(returning: $0) }
            }
        }
        #expect(throws: (any Error).self) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("chat-result.json").path))
    }

    @Test func scopedRequests() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var control = ChatCapture(folder: root)
        let other = ChatCapture(folder: root.appendingPathComponent("another"))
        #expect(control.poll(at: 1) == nil)
        try control.mark("pause")
        #expect(control.poll(at: 1.05) == nil)
        #expect(control.poll(at: 1.2) == .pause)
        #expect(other.request == nil)
        try control.mark("stop")
        #expect(control.poll(at: 1.4) == .stop)
        #expect(throws: (any Error).self) { try control.mark("stop") }
    }

    @Test func acceptOrHoldLonger() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1, sourceSteps: [2])
        func result(_ outcome: RecordingReport.Outcome, eligible: Int) -> ChatCapture.Summary {
            ChatCapture.Summary(
                RecordingReport(
                    version: 1, sessionID: UUID(), stream: "time/camera", started: "start", cameraKey: "key",
                    scenario: plan, duration: 1, frames: 31, failed: 0, dropped: 0, gaps: 0, changes: 0,
                    longestInterval: 0.034, presentationP95MS: nil,
                    visits: [
                        .init(sourceIndex: 2, outcome: outcome, correctAnswer: true, frames: 10, eligible: eligible)
                    ]))
        }
        let accepted = result(.correct, eligible: 3)
        #expect(accepted.recommendation == "accept" && accepted.missing.isEmpty)
        let short = result(.tooShort, eligible: 0)
        #expect(short.recommendation == "hold_longer_and_repeat" && short.missing == [2])
    }
}
