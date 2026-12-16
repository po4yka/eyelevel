import CoreGraphics
import Foundation
import Testing
import simd

struct NormalizationTests {
    private let lens = NormalizationCamera(
        width: 640, height: 480, fx: 520, fy: 510, cx: 313, cy: 244,
        k1: -0.17, k2: 0.035, k3: 0.001, p1: 0.002, p2: -0.003)
    private let anchors = EyeAnchors(first: ImagePoint(165, 140), second: ImagePoint(304, 176))

    @Test func projectedAnchorsAndInverse() throws {
        for region in [NormalizedRegion.eyes, .face] {
            let warp = try Normalization(camera: lens, anchors: anchors, region: region)
            let half = ImagePoint(region.separation / 2, 0)
            #expect(try simd_distance(warp.project(anchors.first), region.center - half) < 1e-6)
            #expect(try simd_distance(warp.project(anchors.second), region.center + half) < 1e-6)
            #expect(abs(warp.rotation.determinant - 1) < 1e-10)
            for point in [ImagePoint(0.5, 0.5), region.center, ImagePoint(220, 93)] {
                #expect(try simd_distance(warp.project(warp.source(point)), point) < 1e-5)
            }
            let forward = warp.rotation.transpose.columns.2
            #expect(try simd_distance(warp.direction(forward), SIMD3(0, 0, 1)) < 1e-9)
            #expect(throws: GeometryFailure.self) { try warp.direction(.zero) }
        }
    }

    @Test func trainingReference() throws {
        let warp = try Normalization(camera: lens, anchors: anchors, region: .eyes)
        let source = try warp.source(ImagePoint(83.5, 29.5))
        let pixel = try warp.project(ImagePoint(270, 191))
        let direction = try warp.direction(SIMD3(0.2, 0.4, -1))
        #expect(simd_distance(source, ImagePoint(193.57922621, 104.91144703)) < 1e-6)
        #expect(simd_distance(pixel, ImagePoint(163.22387045, 84.05214660)) < 1e-6)
        #expect(simd_distance(direction, SIMD3(0.09307244, 0.18895125, -0.97756583)) < 1e-6)
    }

    @Test func rejectInvalidGeometry() throws {
        #expect(throws: GeometryFailure.self) { try lens.validate(width: 480, height: 640) }
        #expect(throws: GeometryFailure.self) { try EyeAnchors(contours: []) }
        #expect(throws: GeometryFailure.self) {
            try EyeAnchors(first: anchors.second, second: anchors.first).validate(lens)
        }
        #expect(throws: GeometryFailure.self) { try EyeAnchors(first: .zero, second: ImagePoint(2, 0)).validate(lens) }
        #expect(throws: GeometryFailure.self) {
            try EyeAnchors(first: .zero, second: ImagePoint(.nan, 0)).validate(lens)
        }
    }

    @Test func blinkAndTrackingLoss() throws {
        func eye(_ x: CGFloat, _ h: CGFloat) -> [CGPoint] {
            [
                CGPoint(x: x - 16, y: 50), CGPoint(x: x, y: 50 - h),
                CGPoint(x: x + 16, y: 50), CGPoint(x: x, y: 50 + h),
            ]
        }
        let a = try EyeAnchors(contours: [eye(160, 7), eye(80, 6)])
        let closed = try EyeAnchors(contours: [eye(80, 0), eye(160, 0)])
        #expect(a.offset(from: closed) == 0)
        var tracking = EyeTracking()
        let moved = try EyeAnchors(contours: [eye(82, 7), eye(162, 6)])
        _ = tracking.update(a, index: 0, time: 0, reset: false)
        let filtered = tracking.update(moved, index: 1, time: 0.033, reset: false)
        #expect(filtered.first.x > 80 && filtered.first.x < 82)
        #expect(tracking.update(a, index: 2, time: 0.066, reset: true).first == a.first)
        #expect(tracking.update(moved, index: 7, time: 0.08, reset: false).first == moved.first)
        #expect(tracking.update(a, index: 8, time: 1, reset: false).first == a.first)
    }

    @Test func metalUsesPhysicalCoordinates() throws {
        let renderer = try NormalizedCrop()
        let image = try ramp()
        let warp = try Normalization(camera: lens, anchors: anchors, region: .eyes)
        let output = try renderer.render(image, warp: warp)
        #expect(output.coverage == 1)
        let data = try #require(output.image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        for (x, y) in [(3, 9), (128, 64), (243, 100)] {
            let p = try warp.source(ImagePoint(Double(x) + 0.5, Double(y) + 0.5))
            let offset = 4 * (y * 256 + x)
            let position = ImagePoint(Double(bytes[offset]), Double(bytes[offset + 1])) / 4
            let expected = ImagePoint(
                (p.x - 0.5).truncatingRemainder(dividingBy: 64),
                (p.y - 0.5).truncatingRemainder(dividingBy: 64))
            #expect(simd_distance(position, expected) < 0.25)
            #expect(bytes[offset + 3] == 255)
        }
        let edge = EyeAnchors(first: ImagePoint(5, 25), second: ImagePoint(100, 25))
        let partial = try renderer.render(image, warp: Normalization(camera: lens, anchors: edge, region: .face))
        #expect(partial.coverage > 0 && partial.coverage < 1)
    }

    private func ramp() throws -> CGImage {
        var pixels = [UInt8]()
        for y in 0..<480 {
            for x in 0..<640 { pixels.append(contentsOf: [UInt8((x % 64) * 4), UInt8((y % 64) * 4), 0, 255]) }
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(
            CGImage(
                width: 640, height: 480, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 2560,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
