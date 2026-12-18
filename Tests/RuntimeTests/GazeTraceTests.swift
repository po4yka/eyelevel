import Foundation
import Testing

struct GazeTraceTests {
    private func sample(_ time: Double, _ x: Double?, reset: Bool = false) -> GazeTrace.Sample {
        .init(time: time, reset: reset, right: x.map { CGPoint(x: $0, y: 0.25) }, left: CGPoint(x: 0.5, y: 0.25))
    }

    @Test func continuity() {
        let input = [
            sample(0, 0), sample(0.02, 1), sample(0.05, nil), sample(0.07, 0),
            sample(0.09, -0.1), sample(0.11, 0), sample(0.14, 0, reset: true),
            sample(0.31, 0), sample(0.31, 0), sample(0.30, 0), sample(0.34, 0),
        ]
        let trace = GazeTrace(input[...], eye: .right)
        #expect(trace.offscreen == 1)
        #expect(trace.missing == 1)
        #expect(trace.vertices.map(\.connected) == [false, true, false, false, false, false, false, false, true])
        #expect(abs(trace.seconds - 0.06) < 1e-9)
        #expect(trace.vertices[0].seconds == 0.01)
        #expect(trace.vertices[1].seconds == 0.01)
        #expect(GazeTrace(input[...], eye: .left).vertices.count == input.count)
        let both = GazeTrace(input[...], eye: .binocular)
        #expect(both.vertices.first?.point.x == 0.25)
        #expect(both.missing == 1)
    }

    @Test func weightedHeat() throws {
        let input = [sample(0, 0), sample(0.08, 0), sample(0.1, 1, reset: true), sample(0.12, 1), sample(0.14, 1)]
        let trace = GazeTrace(input[...], eye: .right)
        let heat = GazeHeat(trace, aspect: 2, radius: 0.025)
        #expect(heat.width == 2 * heat.height)
        let row = heat.width * (heat.height / 4)
        #expect(heat.values[row] == 0.08)
        #expect(heat.peak == 0.08)
        #expect(abs(heat.values[row + heat.width - 1] - 0.04) < 1e-9)
        #expect(heat.values[row + 3] == heat.values[row + 3 * heat.width])
        let image = try #require(heat.image())
        #expect(image.width == heat.width && image.height == heat.height)
        let isolated = GazeTrace(input[1...2], eye: .right)
        #expect(GazeHeat(isolated, aspect: 0.5, radius: 0.04).image() == nil)
    }

    @Test func boundedHistory() {
        var history = GazeHistory()
        for i in 0...800 { history.append(sample(Double(i) / 100, 0)) }
        #expect(history.samples.count == 600)
        history.append(sample(17, 0))
        #expect(history.samples.first?.time == 7)
        history.append(sample(1, 0))
        #expect(history.samples.count == 1)
    }
}
