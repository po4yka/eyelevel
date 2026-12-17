import Foundation
import Testing

struct TargetTimingTests {
    private let target = FixationTarget(index: 0, x: 0.5, y: 0.5, orientation: .right)

    @Test func confirmedBoundaries() throws {
        var session = FixationSession(targets: [target, target], start: 1)
        let first = session.tick(at: 2)
        let show = try #require(first)
        var gate = PresentationGate()
        let request = try gate.submit(show, at: 2.01)
        #expect(throws: RecorderError.self) { _ = try gate.submit(show, at: 2.02) }
        gate.key(.right, at: 2.2)
        #expect(gate.queuedKey?.1 == 2.2)
        let event = try gate.confirm(request, at: 2.1, received: 2.3)
        #expect(event.timing?.presentedSeconds == 2.1)
        #expect(throws: RecorderError.self) { _ = try gate.confirm(request, at: 2.1, received: 2.4) }
        session.presented(event, at: 2.1)
        #expect(session.answer(.right, at: 2.05) == nil)
        #expect(session.tick(at: 7.01) == nil)
        let response = session.answer(.right, at: 7.02)
        let answer = try #require(response)
        #expect(answer.isCorrect)
        session.presented(answer, at: 7.3)
        #expect(session.tick(at: 7.9) == nil)
        #expect(session.tick(at: 8)?.kind == .shown)
    }

    @Test(arguments: [0, 1.9, 2.2, Double.nan, Double.infinity])
    func invalidPresentation(_ time: Double) throws {
        let show = TargetEvent(kind: .shown, hostSeconds: 2, target: target)
        let request = TargetSubmission(event: show, requested: 2)
        #expect(throws: RecorderError.self) { _ = try request.confirmed(at: time, received: 2.1) }
        #expect(throws: RecorderError.self) { _ = try request.confirmed(at: 2.1, received: 4.01) }
    }
}

extension TargetTimingTests {
    @Test func focusDuringPresentation() throws {
        var gate = PresentationGate()
        let show = TargetEvent(kind: .shown, hostSeconds: 1, target: target)
        let submission = try gate.submit(show, at: 1.1)
        gate.key(.down, at: 1.05)
        #expect(gate.queuedKey == nil)
        gate.key(.right, at: 1.2)
        gate.key(.left, at: 1.21)
        #expect(gate.queuedKey?.0 == .right)
        gate.interrupt()
        #expect(gate.lostFocus)
        _ = try gate.confirm(submission, at: 1.18, received: 1.3)
        #expect(gate.queuedKey == nil && !gate.lostFocus)
    }
}
