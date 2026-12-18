import Foundation
import Testing

struct GazeStabilizerTests {
    private func filter(_ mode: GazeStabilizer.Mode = .balanced) -> GazeStabilizer {
        GazeStabilizer(width: 1920, height: 1080, mode: mode)
    }

    private func frame(_ t: Double, _ right: Double?, _ left: Double?, quality: Double = 1, reset: Bool = false)
        -> GazeStabilizer.Frame
    {
        func eye(_ x: Double?) -> GazeStabilizer.Eye? {
            x.map { .init(point: CGPoint(x: $0, y: 0.45), quality: quality) }
        }
        return .init(time: t, reset: reset, right: eye(right), left: eye(left))
    }

    @Test func fixationAndSaccade() throws {
        func rms(_ mode: GazeStabilizer.Mode) throws -> Double {
            var processor = filter(mode)
            var energy = 0.0
            for i in 0..<120 {
                let x = 0.5 + (i.isMultiple(of: 2) ? 0.006 : -0.006)
                let input = frame(Double(i) / 30, x, x)
                let result = processor.update(input)
                let point = try #require(result.right)
                if mode == .off {
                    #expect(result.right == input.right?.point)
                    #expect(result.left == input.left?.point)
                }
                if i >= 30 { energy += pow(point.x - 0.5, 2) }
            }
            let jump = processor.update(frame(4, 0.85, 0.87))
            #expect(jump.right?.x == 0.85 && jump.left?.x == 0.87)
            return sqrt(energy / 90)
        }
        let off = try rms(.off)
        let balanced = try rms(.balanced)
        let steady = try rms(.steady)
        #expect(balanced < off * 0.4)
        #expect(steady < balanced)
    }

    @Test func outlierAndRecovery() {
        var processor = filter()
        _ = processor.update(frame(0, 0.4, 0.45))
        let spike = processor.update(frame(0.03, 0.92, 0.45))
        #expect(spike.right?.x == 0.4 && spike.left?.x == 0.45)
        #expect(processor.update(frame(0.06, 0.4, 0.45)).right?.x == 0.4)
        #expect(processor.update(frame(0.09, 0.85, nil)).right?.x == 0.4)
        let confirmed = processor.update(frame(0.12, 0.86, nil))
        #expect(confirmed.right?.x == 0.86 && confirmed.left == nil)
        let lost = processor.update(frame(0.15, nil, nil))
        #expect(lost.left == nil && lost.right == nil)
        #expect(processor.update(frame(0.18, -0.2, 1.4)).left?.x == 1.4)
    }

    @Test func resetAndClock() {
        var processor = filter(.steady)
        _ = processor.update(frame(1, 0.4, 0.4))
        for sample in [
            frame(1.04, 0.41, nil, reset: true), frame(1.3, 0.42, nil),
            frame(1.3, 0.43, nil), frame(1.2, 0.44, nil),
        ] {
            #expect(processor.update(sample).right == sample.right?.point)
        }
        #expect(processor.update(frame(.nan, 0.9, 0.4)).right == nil)
        #expect(processor.update(frame(1.24, 0.92, .nan)).left == nil)
        #expect(processor.update(frame(1.27, 0.6, 0.5, quality: -1)).right == nil)
    }

    @Test func pursuitAndConfidence() throws {
        func step(_ quality: Double, _ interval: Double) throws -> Double {
            var processor = filter()
            _ = processor.update(frame(0, 0.5, nil))
            return try #require(processor.update(frame(interval, 0.502, nil, quality: quality)).right).x
        }
        #expect(try step(0.2, 0.03) < step(0.95, 0.03))
        #expect(try step(1, 0.02) < step(1, 0.05))
        for fps in [24, 30, 60] {
            var processor = filter()
            for i in 0...fps {
                let x = 0.2 + 0.5 * Double(i) / Double(fps)
                let result = processor.update(frame(Double(i) / Double(fps), x, x))
                let point = try #require(result.right)
                #expect(abs(point.x - x) < 0.03)
            }
        }
    }
}
