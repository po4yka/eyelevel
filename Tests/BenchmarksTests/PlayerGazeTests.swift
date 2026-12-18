import CoreMedia
import Foundation
import Testing

struct PlayerGazeTests {
    private let id = UUID()
    private let pixels = [2000, 1000]

    private func timeline(_ ticks: [Int], stream: Bool = true, gaps: Set<Int> = []) throws -> PlayerTimeline {
        var value = try PlayerTimeline(
            times: ticks.map { CMTime(value: Int64(31000 + $0), timescale: 1000) },
            gaps: gaps, sessionID: stream ? id : nil)
        value.displayPixels = stream ? pixels : nil
        return value
    }

    private func input(_ ticks: [Int], events: [GazeEvent] = [], session: String? = nil) -> AreaStudy.Input {
        let samples = ticks.enumerated().map { i, tick in
            let point = CGPoint(x: Double(i) / 8, y: 0.5)
            return GazeTrace.Sample(
                time: Double(tick) / 1000, reset: i == 5, right: i == 6 ? nil : point,
                left: i == 7 ? CGPoint(x: 1.25, y: 0.5) : point)
        }
        return .init(
            session: session ?? id.uuidString, day: "2026-12-01", scenario: "grid", fit: "fit",
            samples: samples, events: events)
    }

    @Test func seekAndHistory() throws {
        let ticks = [0, 30, 70, 100, 135, 165, 190, 230, 260]
        let fixation = GazeEvent(
            kind: .fixation, start: 0, end: 0.1, first: 0, last: 3,
            origin: .zero, destination: .zero, center: .zero, spread: 0, peak: 0)
        let shift = GazeEvent(
            kind: .saccade, start: 0.1, end: 0.135, first: 3, last: 4,
            origin: .zero, destination: .zero, center: .zero, spread: 0, peak: 0)
        let track = try PlayerGaze(
            input: input(ticks, events: [fixation, shift]), display: pixels, timeline: timeline(ticks))
        #expect(track.fixationFrames == [0] && track.saccadeFrames == [3])
        #expect(track.snapshot(frame: 4, eye: .binocular, seconds: 2)?.active?.kind == .saccade)
        let earlier = try #require(track.snapshot(frame: 1, eye: .right, seconds: 2))
        #expect(earlier.points.count == 2 && earlier.time == 0.03)
        #expect(earlier.circles.first?.center.x == 0.0625)
        #expect(earlier.circles.first?.seconds == 0.03)
        #expect(track.snapshot(frame: 4, eye: .right, seconds: 0.05)?.points.count == 2)
        #expect(track.snapshot(frame: 5, eye: .right, seconds: 2)?.points.count == 1)
        #expect(track.snapshot(frame: 6, eye: .binocular, seconds: 2)?.points.isEmpty == true)
        #expect(track.snapshot(frame: 6, eye: .left, seconds: 2)?.points.count == 2)
        #expect(track.snapshot(frame: 7, eye: .left, seconds: 2)?.outside == true)
        #expect(track.snapshot(frame: 8, eye: .left, seconds: 2)?.points.count == 1)
        #expect(track.snapshot(frame: 9, eye: .right, seconds: 2) == nil)
    }

    @Test func recordingIdentity() throws {
        let ticks = [0, 30, 75, 110]
        let video = try timeline(ticks, gaps: [2])
        let track = try PlayerGaze(input: input(ticks), display: pixels, timeline: video)
        #expect(track.snapshot(frame: 3, eye: .right, seconds: 5)?.points.count == 2)
        for invalid in [input([0, 30, 76, 110]), input([0, 30]), input(ticks, session: UUID().uuidString)] {
            #expect(throws: LocalFailure.self) { try PlayerGaze(input: invalid, display: pixels, timeline: video) }
        }
        #expect(throws: LocalFailure.self) { try PlayerGaze(input: input(ticks), display: [20, 10], timeline: video) }
        #expect(throws: LocalFailure.self) {
            try PlayerGaze(
                input: input(ticks), display: pixels, timeline: video,
                screen: .init(session: id.uuidString, offset: 0, aspect: 2))
        }
    }

    @Test func delayedFirstMatch() throws {
        let source = input([0, 30, 60, 90])
        let video = try timeline([0, 10, 100, 110], stream: false)
        let track = try PlayerGaze(
            input: source, display: pixels, timeline: video,
            screen: .init(session: id.uuidString, offset: -0.02, aspect: 2))
        for first in 0...2 {
            let snapshot = try #require(track.snapshot(frame: 2, eye: .right, seconds: 5, firstFrame: first))
            #expect(snapshot.history.map(\.time) == [0.06])
            #expect(track.snapshot(frame: 3, eye: .right, seconds: 5, firstFrame: first)?.points.count == 2)
        }
    }

    @Test func differentFrameRates() throws {
        let source = input([0, 40, 80, 240, 280])
        let video = try timeline([0, 20, 70, 100, 210, 260, 320], stream: false)
        func sync(_ offset: Double, aspect: Double = 2) throws -> PlayerGaze {
            try PlayerGaze(
                input: source, display: pixels, timeline: video,
                screen: .init(session: id.uuidString, offset: offset, aspect: aspect))
        }
        let track = try sync(-0.02)
        #expect(track.snapshot(frame: 0, eye: .right, seconds: 5) == nil)
        #expect(track.snapshot(frame: 1, eye: .right, seconds: 5)?.time == 0)
        #expect(track.snapshot(frame: 2, eye: .right, seconds: 5)?.time == 0.04)
        #expect(track.snapshot(frame: 3, eye: .right, seconds: 5)?.time == 0.08)
        #expect(track.snapshot(frame: 4, eye: .right, seconds: 5) == nil)
        #expect(track.snapshot(frame: 5, eye: .right, seconds: 5)?.points.count == 1)
        #expect(track.snapshot(frame: 6, eye: .right, seconds: 5) == nil)
        #expect(try sync(0.04).snapshot(frame: 0, eye: .right, seconds: 5)?.time == 0.04)
        #expect(throws: LocalFailure.self) { try sync(0, aspect: 1) }
        #expect(throws: LocalFailure.self) { try sync(1) }
        #expect(throws: LocalFailure.self) { try sync(.nan) }
    }
}
