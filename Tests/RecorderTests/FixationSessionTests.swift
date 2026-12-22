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
        #expect(session.answer(.up, at: 10.6) == nil)
        #expect(session.visible == targets[0])
        let correct = session.answer(.up, at: 12)
        #expect(correct?.kind == .answered && correct?.isCorrect == true && correct?.hostSeconds == 12)
        // The symbol is not on the screen from the answer, and a second answer has no event.
        #expect(session.visible == nil && session.answer(.up, at: 12.1) == nil && session.tick(at: 12.6) == nil)
        #expect(session.tick(at: 12.7)?.target == targets[1])
        let wrong = session.answer(.right, at: 13)
        #expect(wrong?.isCorrect == false && wrong?.answer == .right && !session.isFinished)
        #expect(session.tick(at: 13.7)?.target == targets[2] && session.tick(at: 18.6) == nil)
        #expect(session.tick(at: 18.7) == TargetEvent(kind: .timeout, hostSeconds: 18.7, target: targets[2]))
        #expect(session.isFinished && session.tick(at: 30) == nil && session.finish(at: 31, cutoff: 31) == nil)

        // An answer after the time for an answer is a timeout. The end of a recording removes a symbol with an event.
        var late = FixationSession(targets: targets, start: 0)
        #expect(late.tick(at: 0.7)?.kind == .shown && late.answer(.up, at: 5.7)?.kind == .timeout)
        #expect(late.tick(at: 6.4)?.target == targets[1])
        #expect(
            late.finish(at: 7, cutoff: 6.9)
                == TargetEvent(kind: .ended, hostSeconds: 7, target: targets[1], captureCutoffSeconds: 6.9))
        #expect(late.isFinished && late.visible == nil && late.tick(at: 20) == nil)

        // A window without the keyboard removes the symbol with an event. The next target comes after the pause.
        var lost = FixationSession(targets: targets, start: 0)
        #expect(lost.interrupt(at: 0.5) == nil && lost.tick(at: 0.7)?.kind == .shown)
        #expect(lost.interrupt(at: 2) == TargetEvent(kind: .interrupted, hostSeconds: 2, target: targets[0]))
        #expect(lost.visible == nil && lost.interrupt(at: 2.1) == nil && lost.tick(at: 2.6) == nil)
        #expect(lost.tick(at: 2.7)?.target == targets[1])
    }

    @Test("No target appears before the first camera frame, and a visible target keeps its timeout")
    func waitForCamera() {
        let targets = [Orientation.up, .left].enumerated().map {
            FixationTarget(index: $0.offset, x: 0.5, y: 0.5, orientation: $0.element)
        }
        var session = FixationSession(targets: targets, start: 0)
        #expect(session.tick(at: 0.7, capturing: false) == nil && session.tick(at: 9, capturing: false) == nil)
        #expect(session.visible == nil && !session.isFinished)
        #expect(session.tick(at: 9.1) == TargetEvent(kind: .shown, hostSeconds: 9.1, target: targets[0]))
        #expect(session.tick(at: 14.1, capturing: false)?.kind == .timeout)
    }

    @Test("The target log gives its session and its events, and a log that is not complete gives an error")
    func log() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var session = TargetSession(
            sessionID: UUID(), displayName: "Display", widthPoints: 1728, heightPoints: 1117, topInsetPoints: 38,
            widthPixels: 3456,
            heightPixels: 2234,
            widthMillimeters: 345, heightMillimeters: 223, symbolPoints: 28, captureTimestampsOnHostClock: true)
        let legacy = try JSONEncoder().encode(session)
        #expect(try JSONDecoder().decode(TargetSession.self, from: legacy).symbolStyle == nil)
        session.symbolStyle = .arrow
        let target = FixationTarget(index: 0, x: 0.05, y: 0.95, orientation: .left)
        let events = try [
            TargetEvent(kind: .shown, hostSeconds: 1, target: target),
            TargetEvent(kind: .answered, hostSeconds: 2, target: target, answer: .left),
        ].map { try $0.testPresentation() }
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
            try (Data(kept.joined(separator: [0x0A])) + Data([10])).write(to: file)
            #expect(throws: RecorderError.self) { _ = try TargetLog.read(directory: directory) }
        }
    }

    @Test("The target log rejects impossible events even when the event count is correct")
    func malformedEvents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = TargetSession(
            sessionID: UUID(), displayName: "Display", widthPoints: 100, heightPoints: 100, topInsetPoints: 0,
            widthPixels: 100, heightPixels: 100, widthMillimeters: 100, heightMillimeters: 100,
            symbolPoints: 28, captureTimestampsOnHostClock: true)
        let target = FixationTarget(index: 0, x: 0.5, y: 0.5, orientation: .up)
        let shown = TargetEvent(kind: .shown, hostSeconds: 1, target: target)
        let response = TargetEvent(kind: .answered, hostSeconds: 2, target: target, answer: .up)
        let offGrid = FixationTarget(index: 0, x: 0, y: 0.5, orientation: .up)
        let next = FixationTarget(index: 1, x: 0.05, y: 0.5, orientation: .up)
        for events in [
            [
                TargetEvent(kind: .shown, hostSeconds: 1, target: offGrid),
                TargetEvent(kind: .ended, hostSeconds: 2, target: offGrid),
            ],
            [
                shown, response, TargetEvent(kind: .shown, hostSeconds: 2, target: next),
                TargetEvent(kind: .ended, hostSeconds: 3, target: next),
            ],
            [response], [shown], [shown, shown],
            [shown, TargetEvent(kind: .answered, hostSeconds: 2, target: target)],
            [shown, TargetEvent(kind: .answered, hostSeconds: 0, target: target, answer: .up)],
            [shown, TargetEvent(kind: .answered, hostSeconds: 6, target: target, answer: .up)],
        ] {
            let path = directory.appendingPathComponent(UUID().uuidString)
            let log = try TargetLog(directory: path, session: session)
            for event in events { try log.append(event.testPresentation()) }
            try log.close()
            #expect(throws: RecorderError.self) { _ = try TargetLog.read(directory: path) }
        }
    }

    @Test("The recorder bounds duration and target count and checks physical paths")
    func limits() throws {
        for text in ["inf", "1e999", "nan", "0", "-1", "86401"] {
            #expect(RecordingLimits(seconds: text, targets: nil) == nil)
        }
        for text in ["", "0", "-1", String(Int.max)] {
            #expect(RecordingLimits(seconds: "60", targets: text) == nil)
        }
        #expect(RecordingLimits(seconds: "60", targets: "20")?.targets == 20)
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: dir) }
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "--quiet", dir.path]
        git.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        try git.run()
        git.waitUntilExit()
        try #require(git.terminationStatus == 0)
        let ignore = dir.appendingPathComponent(".gitignore")
        try Data("!data/\n!data/**\n".utf8).write(to: ignore)
        #expect(throws: RecorderError.self) { _ = try RecordingLimits.directory(dir.path + "/data/records") }
        try Data("data/\n".utf8).write(to: ignore)
        try manager.createDirectory(at: dir.appendingPathComponent("data"), withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: dir.appendingPathComponent("data/link"), withDestinationURL: dir)
        for path in ["relative", dir.path, dir.path + "/App", dir.path + "/data/../App", dir.path + "/data/link/App"] {
            #expect(throws: RecorderError.self) { _ = try RecordingLimits.directory(path) }
        }
        #expect(try RecordingLimits.directory(dir.path + "/data/records").lastPathComponent == "records")
    }

    @Test("Loss and recovery of keyboard focus cannot extend the recording or show a late target")
    func deadline() {
        let window = RecordingWindow(start: 10, seconds: 60)
        #expect(window.action(at: 10, isKeyWindow: true) == .advance)
        #expect(window.action(at: 69, isKeyWindow: false) == .interrupt)
        #expect(window.action(at: 70, isKeyWindow: false) == .end)
        #expect(window.action(at: 71, isKeyWindow: true) == .end)
        #expect(!window.contains(70))
    }
}

extension TargetEvent {
    func testPresentation() throws -> TargetEvent {
        try TargetSubmission(event: self, requested: hostSeconds).confirmed(
            at: max(hostSeconds, 0.001), received: max(hostSeconds, 0.001))
    }
}
