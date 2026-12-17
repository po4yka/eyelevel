import CoreGraphics
import Foundation
import Testing

struct IrisTests {
    private func patch(x: Double = 44.2, y: Double = 27.7, opening: Double = 0.34) -> IrisPatch {
        var pixels = [UInt8](repeating: 180, count: 6144)
        for i in pixels.indices {
            let dx = Double(i % 96) - x
            let dy = Double(i / 96) - y
            let edge = hypot(dx, dy) - 14
            pixels[i] = UInt8(min(180, max(30, 105 + edge * 70)))
            if hypot(dx + 3, dy + 1) <= 2 { pixels[i] = 255 }
            if abs(dy) > 10 { pixels[i] = 90 }
        }
        return IrisPatch(pixels: pixels, opening: opening)
    }

    @Test(arguments: [35.3, 44.2, 51.7, 59.6])
    func recoverArcs(x: Double) throws {
        let sample = patch(x: x)
        let fit = try #require(IrisDetector(sample.pixels, opening: sample.opening)?.fit())
        #expect(abs(fit.x - x) < 1.2)
        #expect(abs(fit.y - 27.7) < 1.5)
        #expect(abs(fit.radius - 14) < 1.2)
        #expect((0...1).contains(fit.quality))
    }

    @Test(arguments: [30, 64])
    func rejectBrightDistractor(center: Int) throws {
        var pixels = [UInt8](repeating: 160, count: 6144)
        for i in pixels.indices {
            let x = i % 96
            let y = Double(i / 96 - 29)
            if hypot(Double(x - center), y) < 14 { pixels[i] = 40 }
            let distance = hypot(Double(x - (94 - center)), y)
            if distance < 17 { pixels[i] = distance < 13 ? 100 : 230 }
        }
        let fit = try #require(IrisDetector(pixels, opening: 0.35, midY: 29)?.fit())
        #expect(abs(fit.x - Double(center)) < 1)
        #expect(abs(fit.y - 29) < 1)
        #expect(abs(fit.radius - 14) < 1)
    }

    @Test(arguments: [-1.0, 1.0])
    func refineForeshortenedEye(side: Double) throws {
        let x = 47.5 + side * 8
        var pixels = [UInt8](repeating: 40, count: 6144)
        for i in pixels.indices {
            let dx = Double(i % 96) - x
            if hypot(dx, Double(i / 96) - 28) > 13 { pixels[i] = dx * side > 0 ? 120 : 200 }
        }
        func measure(_ width: Double?) throws -> IrisFit {
            let narrow = IrisPatch(pixels: pixels, opening: 0.34, sourceWidth: 64)
            let other = IrisPatch(pixels: pixels, opening: 0.34, sourceWidth: width)
            var tracker = IrisTracking(input: .vision)
            let pair = tracker.update(
                right: side < 0 ? narrow : other, left: side < 0 ? other : narrow, index: 0, time: 0, reset: false)
            return try #require((side < 0 ? pair.right : pair.left).fit)
        }
        let base = try measure(nil)
        let equal = try measure(64)
        let adjusted = try measure(80)
        #expect(base.x == equal.x)
        #expect((adjusted.x - base.x) * side > 1)
        #expect(abs(adjusted.x - base.x) <= 3)
        #expect(adjusted.y == base.y && adjusted.radius == base.radius)
        #expect(try measure(50).x == base.x)
    }

    @Test func rejectWeakEyes() {
        let flat = [UInt8](repeating: 75, count: 6144)
        #expect(IrisDetector(flat, opening: 0.3)?.fit() == nil)
        #expect(IrisDetector([], opening: 0.3) == nil)
        #expect(IrisDetector(flat, opening: .nan) == nil)
        var tracker = IrisTracking(input: .measurements)
        let result = tracker.update(right: patch(), left: nil, index: 0, time: 0, reset: true)
        #expect(result.right.fit != nil && result.left.state == .missing)
        let lost = tracker.update(right: nil, left: patch(), index: 1, time: 0.03, reset: false)
        #expect(lost.right.fit == nil && lost.left.motion == nil)
    }

    @Test func motionAndReset() throws {
        var tracker = IrisTracking(input: .measurements)
        let open = patch()
        let shut = patch(opening: 0.04)
        _ = tracker.update(right: open, left: open, index: 0, time: 0, reset: true)
        let moved = tracker.update(right: patch(x: 49), left: open, index: 1, time: 0.03, reset: false)
        let motion = try #require(moved.right.motion)
        #expect(motion.x > 0 && motion.x < 0.1)
        let blink = tracker.update(right: shut, left: shut, index: 2, time: 0.06, reset: false)
        #expect(blink.right.state == .blink && blink.left.fit == nil)
        let back = tracker.update(right: open, left: open, index: 3, time: 0.09, reset: false)
        #expect(back.left.motion == nil)
        let seek = tracker.update(right: open, left: open, index: 7, time: 0.12, reset: false)
        #expect(seek.right.motion == nil)
        let gap = tracker.update(right: open, left: open, index: 8, time: 0.15, reset: true)
        #expect(gap.right.motion == nil)
    }

    @Test func sourceCoordinates() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 240, height: 150, bitsPerComponent: 8, bytesPerRow: 240,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 150))
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fillEllipse(in: CGRect(x: 77, y: 81, width: 28, height: 28))
        let image = try #require(context.makeImage())
        let contour = [CGPoint(x: 64, y: 59), CGPoint(x: 96, y: 44), CGPoint(x: 128, y: 59), CGPoint(x: 96, y: 66)]
        let geometry = try #require(IrisGeometry(contour, axis: ImagePoint(1, 0)))
        let sample = try #require(geometry.patch(image))
        let fit = try #require(IrisDetector(sample.pixels, opening: sample.opening, midY: sample.midY)?.fit())
        let point = geometry.source(fit.x, fit.y)
        #expect(abs(point.x - 91) < 1)
        #expect(abs(point.y - 55) < 1.5)
    }

    @Test func rejectFitBeyondLids() throws {
        var sample = patch()
        sample.contour = [ImagePoint(15, 32), ImagePoint(47, 30), ImagePoint(79, 32), ImagePoint(47, 42)]
        let fit = try #require(IrisDetector(sample.pixels, opening: sample.opening)?.fit())
        #expect(!sample.contains(fit))
        var tracker = IrisTracking(input: .vision)
        let result = tracker.update(right: sample, left: patch(), index: 0, time: 0, reset: false)
        #expect(result.right.state == .weak && result.right.fit == nil)
        #expect(result.left.state == .visible)
        sample.contour = [ImagePoint(15, 32), ImagePoint(47, 17), ImagePoint(79, 32), ImagePoint(47, 42)]
        #expect(sample.contains(fit))
        sample.contour.reverse()
        #expect(sample.contains(fit))
    }

    @Test func narrowReopeningDoesNotRestoreFit() {
        var tracker = IrisTracking(input: .vision)
        var result = IrisPair(right: .init(state: .missing), left: .init(state: .missing), phase: .unavailable)
        for (i, opening) in [0.3, 0.06, 0.06, 0.20].enumerated() {
            let sample = patch(opening: opening)
            result = tracker.update(right: sample, left: sample, index: i, time: Double(i) / 30, reset: false)
        }
        #expect(result.phase == .reopening)
        #expect(result.left.state == .narrow && result.right.fit == nil)
    }
}
