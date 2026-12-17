import Foundation
import Testing

struct IrisRobustnessTests {
    /// Crop the visible part of the circle at fixed lid positions, independent of gaze.
    private func sample(x: Double, y: Double, contrast: Double = 120, slope: Double = 0) -> IrisPatch {
        var pixels = [UInt8](repeating: 100, count: 6144)
        for i in pixels.indices where (19...37).contains(i / 96) {
            let column = Double(i % 96)
            let row = Double(i / 96)
            let distance = hypot(column - x, row - y)
            let mix = min(1, max(0, 0.5 + (distance - 14) / 2))
            let luma = 60 + contrast * mix + slope * (column - 48)
            pixels[i] = UInt8(clamping: Int(luma.rounded()))
            if hypot(column - x + 3, row - 28) < 2 { pixels[i] = 255 }
        }
        return IrisPatch(pixels: pixels, opening: 0.34)
    }

    @Test(arguments: [22.5, 25.25, 28.0, 31.75, 34.5])
    func verticalGaze(y: Double) throws {
        for x in [34.25, 48.5, 61.75] {
            let patch = sample(x: x, y: y)
            let fit = try #require(IrisDetector(patch.pixels, opening: patch.opening)?.fit())
            #expect(abs(fit.y - y) < 0.65)
            #expect(abs(fit.x - x) < 0.5)
            #expect(abs(fit.radius - 14) < 0.7)
        }
    }

    @Test func dimArcs() throws {
        let patch = sample(x: 53.4, y: 31.5, contrast: 14, slope: 0.25)
        let fit = try #require(IrisDetector(patch.pixels, opening: patch.opening)?.fit())
        #expect(abs(fit.y - 31.5) < 0.8)
        #expect(abs(fit.x - 53.4) < 0.6)
    }

    @Test func rejectParallelEdges() {
        let pixels: [UInt8] = (0..<6144).map { (34...61).contains($0 % 96) ? 40 : 180 }
        #expect(IrisDetector(pixels, opening: 0.34)?.fit() == nil)
    }

    @Test func rejectAmbiguousArcs() {
        let a = sample(x: 30, y: 28)
        let b = sample(x: 65, y: 28)
        let pixels = zip(a.pixels, b.pixels).map(min)
        #expect(IrisDetector(pixels, opening: 0.34)?.fit() == nil)
    }

    @Test func rejectInvalidVisionOpening() {
        let a = sample(x: 43, y: 28)
        let b = IrisPatch(pixels: a.pixels, opening: 0.7)
        var tracker = IrisTracking(input: .vision)
        let pair = tracker.update(right: b, left: a, index: 0, time: 0, reset: true)
        #expect(pair.right.fit == nil)
        #expect(pair.left.fit != nil)
    }

    @Test func noisyDistractors() {
        var state: UInt64 = 43
        for _ in 0..<24 {
            let noise: [UInt8] = (0..<6144).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return 80 + UInt8((state >> 32) % 41)
            }
            let stripe = noise.enumerated().map { (34...61).contains($0.offset % 96) ? $0.element - 60 : $0.element }
            #expect(IrisDetector(noise, opening: 0.34)?.fit() == nil)
            #expect(IrisDetector(stripe, opening: 0.34)?.fit() == nil)
        }
    }

    @Test func noisyGazeSweep() throws {
        var state: UInt64 = 923
        for i in 0..<36 {
            let x = 30.25 + Double((i * 7) % 36)
            let y = 22.4 + Double((i * 5) % 12)
            let eye = sample(x: x, y: y, contrast: 65, slope: 0.15)
            let pixels = eye.pixels.map { value in
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return UInt8(clamping: Int(value) + Int((state >> 32) % 13) - 6)
            }
            let fit = try #require(IrisDetector(pixels, opening: 0.34)?.fit())
            #expect(hypot(fit.x - x, fit.y - y) < 0.9)
        }
    }
}
