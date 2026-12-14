import Foundation
import Testing

@Suite("Recorder fixation targets")
struct FixationSessionTests {
    /// A generator with a fixed sequence, so that a test has the same targets each time.
    struct FixedGenerator: RandomNumberGenerator {
        var state: UInt64 = 1
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
    }

    @Test("A plan shows each grid position one time in each pass, with more positions near the center")
    func plan() {
        var generator = FixedGenerator()
        let targets = FixationPlan.targets(count: 60, using: &generator)
        #expect(targets.map(\.index) == Array(0..<60))
        #expect(targets.allSatisfy { (0.0...1.0).contains($0.x) && (0.0...1.0).contains($0.y) })
        for pass in [targets[0..<25], targets[25..<50]] {
            #expect(Set(pass.map { "\($0.x) \($0.y)" }).count == 25)
        }
        // Fixed values: more positions near the center, and each symbol of 28 points is on a screen of 1728 x 1117 points.
        let expected = [0.05, 0.3409, 0.5, 0.6591, 0.95]
        #expect(zip(FixationPlan.positions, expected).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect(FixationPlan.positions.count == 5 && 0.05 * 1117 > 14)
        #expect(Set(targets.map(\.orientation)).count == 4)
    }

    @Test("A session shows one target at a time, and each answer and each timeout removes it")
    func session() {
        let targets = [Orientation.up, .left, .down].enumerated().map {
            FixationTarget(index: $0.offset, x: 0.5, y: 0.5, orientation: $0.element)
        }
        var session = FixationSession(targets: targets, start: 10)
        // No symbol and no answer before the first pause ends.
        #expect(session.tick(at: 10.1) == nil && session.answer(.up, at: 10.2) == nil)
        #expect(session.tick(at: 10.7) == TargetEvent(kind: .shown, hostSeconds: 10.7, target: targets[0]))
        #expect(session.visible == targets[0] && session.tick(at: 11) == nil)
        let correct = session.answer(.up, at: 12)
        #expect(correct?.kind == .answered && correct?.isCorrect == true && correct?.hostSeconds == 12)
        // The symbol is not on the screen from the answer, and a second answer has no event.
        #expect(session.visible == nil && session.answer(.up, at: 12.1) == nil && session.tick(at: 12.6) == nil)
        #expect(session.tick(at: 12.7)?.target == targets[1])
        let wrong = session.answer(.right, at: 13)
        #expect(wrong?.isCorrect == false && wrong?.answer == .right && !session.isFinished)
        #expect(session.tick(at: 13.7)?.target == targets[2] && session.tick(at: 18.6) == nil)
        #expect(session.tick(at: 18.7) == TargetEvent(kind: .timeout, hostSeconds: 18.7, target: targets[2]))
        #expect(session.isFinished && session.tick(at: 30) == nil && session.finish(at: 31) == nil)

        // An answer after the time for an answer is a timeout. The end of a recording removes a symbol with an event.
        var late = FixationSession(targets: targets, start: 0)
        #expect(late.tick(at: 0.7)?.kind == .shown && late.answer(.up, at: 5.7)?.kind == .timeout)
        #expect(late.tick(at: 6.4)?.target == targets[1])
        #expect(late.finish(at: 7) == TargetEvent(kind: .ended, hostSeconds: 7, target: targets[1]))
        #expect(late.isFinished && late.visible == nil && late.tick(at: 20) == nil)

        // A window without the keyboard removes the symbol with an event. The next target comes after the pause.
        var lost = FixationSession(targets: targets, start: 0)
        #expect(lost.interrupt(at: 0.5) == nil && lost.tick(at: 0.7)?.kind == .shown)
        #expect(lost.interrupt(at: 2) == TargetEvent(kind: .interrupted, hostSeconds: 2, target: targets[0]))
        #expect(lost.visible == nil && lost.interrupt(at: 2.1) == nil && lost.tick(at: 2.6) == nil)
        #expect(lost.tick(at: 2.7)?.target == targets[1])
    }

    @Test("The target log gives its session and its events, and a log that is not complete gives an error")
    func log() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = TargetSession(
            displayName: "Display", widthPoints: 1728, heightPoints: 1117, topInsetPoints: 38, widthPixels: 3456,
            heightPixels: 2234,
            widthMillimeters: 345, heightMillimeters: 223, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let target = FixationTarget(index: 0, x: 0.05, y: 0.95, orientation: .left)
        let events = [
            TargetEvent(kind: .shown, hostSeconds: 1, target: target),
            TargetEvent(kind: .answered, hostSeconds: 2, target: target, answer: .left),
        ]
        let log = try TargetLog(directory: directory, session: session)
        for event in events { try log.append(event) }
        try log.close()
        let stored = try TargetLog.read(directory: directory)
        #expect(stored.session == session && stored.events == events)
        // A second log does not write over the first one.
        #expect(throws: RecorderError.self) { _ = try TargetLog(directory: directory, session: session) }

        let file = directory.appendingPathComponent(TargetLog.file)
        let lines = try Data(contentsOf: file).split(separator: 0x0A)
        for kept in [Array(lines.dropLast()), [lines[0], lines[1], lines[3]]] {
            try Data(kept.joined(separator: [0x0A])).write(to: file)
            #expect(throws: RecorderError.self) { _ = try TargetLog.read(directory: directory) }
        }
    }
}
