import Foundation
import Testing

struct GazeAreaTests {
    private let left = GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    private let middle = GazeArea(name: "Middle", bounds: CGRect(x: 0.25, y: 0, width: 0.5, height: 1))

    private func sample(_ time: Double, _ x: Double?, reset: Bool = false) -> GazeTrace.Sample {
        .init(time: time, reset: reset, right: x.map { CGPoint(x: $0, y: 0.5) }, left: nil)
    }

    private func fixation(_ start: Double, _ end: Double) -> GazeEvent {
        .init(
            kind: .fixation, start: start, end: end, first: 0, last: 4,
            origin: .zero, destination: .zero, center: .zero, spread: 0, peak: 0)
    }

    @Test func geometryAndPersistence() throws {
        let size = CGSize(width: 600, height: 300)
        let box = try #require(GazeArea.box(from: CGPoint(x: 300, y: 400), to: CGPoint(x: -20, y: 0), size: size))
        #expect(box == left.bounds)
        #expect(GazeArea.box(from: .zero, to: CGPoint(x: 2, y: 100), size: size) == nil)
        #expect(GazeArea.box(from: .zero, to: .zero, size: .zero) == nil)
        let ellipse = GazeArea(name: "Center", bounds: box, shape: .ellipse)
        #expect(ellipse.contains(CGPoint(x: 0.5, y: 0.5)))
        #expect(!ellipse.contains(.zero))
        #expect(left.contains(.zero))
        let encoder = JSONEncoder()
        #expect(try GazeArea.load(encoder.encode([left, ellipse])) == [left, ellipse])
        #expect(try GazeArea.load(encoder.encode([left, left])).isEmpty)
        #expect(try GazeArea.load(encoder.encode([GazeArea(name: "", bounds: .zero)])).isEmpty)
        #expect(GazeArea.load(Data([0])).isEmpty)
    }

    @Test func exclusiveDistribution() throws {
        let samples = [sample(0, 0.2), sample(0.02, 0.5), sample(0.08, 0.6), sample(0.12, 0.9), sample(0.16, 0.3)]
        let trace = GazeTrace(samples[...], eye: .right)
        let stats = GazeDistribution(trace, areas: [left, middle], start: 0, events: [fixation(0, 0.12)])
        #expect(stats.rows.map(\.visits) == [2, 1, 1])
        #expect(stats.rows.map(\.first) == [0, 0.08, 0.12])
        #expect(stats.transitions == [[0, 1, 0], [0, 0, 1], [1, 0, 0]])
        #expect(abs(stats.rows[0].seconds - 0.07) < 1e-9)
        #expect(abs(stats.rows[1].seconds - 0.05) < 1e-9)
        #expect(abs(stats.rows.reduce(0) { $0 + $1.seconds } - stats.total) < 1e-9)
        #expect(stats.rows.map(\.fixations) == [1, 1, 1])
        #expect(abs(stats.rows.reduce(0) { $0 + $1.fixedSeconds } - 0.12) < 1e-9)
        let swapped = GazeDistribution(trace, areas: [middle, left], start: 0, events: [])
        #expect(swapped.rows[0].first == 0.02)
        #expect(abs(stats.rows[0].share - 0.4375) < 1e-9)
        let data = try JSONEncoder().encode(stats)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("share"))
        #expect(!json.contains("lastFixation"))
        #expect(json.contains("transitions"))
    }

    @Test func gapsAndWindow() {
        let samples = [
            sample(1, 0.1), sample(1.04, nil), sample(1.08, 0.3), sample(1.12, 0.4),
            sample(1.14, 0.3, reset: true), sample(1.18, 0.2), sample(1.2, 1.1),
            sample(1.22, 0.7), sample(1.26, 0.6), sample(1.5, 0.1),
        ]
        let trace = GazeTrace(samples[1...], eye: .right)
        let stats = GazeDistribution(trace, areas: [left], start: 1.04, events: [fixation(0.9, 1.12)])
        #expect(stats.rows.map(\.visits) == [2, 1])
        #expect(stats.rows.map(\.fixations) == [1, 0])
        #expect(stats.transitions == [[0, 0], [0, 0]])
        #expect(abs((stats.rows[0].first ?? 0) - 0.04) < 1e-9)
        #expect(abs(stats.rows[0].fixedSeconds - 0.04) < 1e-9)
        let empty = GazeDistribution(GazeTrace(samples[...], eye: .binocular), areas: [left], start: 1, events: [])
        #expect(empty.total == 0 && empty.rows.allSatisfy { $0.first == nil && $0.visits == 0 })
    }

    @Test func liveHistory() {
        var history = GazeHistory()
        history.append(sample(0, 0.1))
        history.append(sample(0.12, 0.1), event: fixation(0, 0.12))
        history.append(sample(0.16, 0.1), event: fixation(0, 0.16))
        #expect(history.fixations.map(\.end) == [0.16])
        history.append(sample(11, 0.1))
        #expect(history.fixations.isEmpty)
        history.append(sample(11.2, 0.1), event: fixation(11, 11.2))
        history.append(sample(1, 0.1))
        #expect(history.fixations.isEmpty)
    }
}
