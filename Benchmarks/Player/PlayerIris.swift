import CoreGraphics
import Foundation
import simd

struct IrisGeometry {
    let middle: ImagePoint
    let step: ImagePoint
    let opening: Double
    let midY: Double
    private let boundary: [ImagePoint]

    init?(_ contour: [CGPoint], axis: ImagePoint) {
        let points = contour.map { ImagePoint($0.x, $0.y) }
        let sorted = points.sorted { simd_dot($0, axis) < simd_dot($1, axis) }
        guard let start = sorted.first, let end = sorted.last else { return nil }
        let width = simd_distance(start, end)
        guard width >= 16, width.isFinite else { return nil }
        let normal = ImagePoint(start.y - end.y, end.x - start.x) / width
        let heights = points.map { simd_dot($0 - start, normal) / width }
        guard let top = heights.min(), let bottom = heights.max() else { return nil }
        middle = (start + end) / 2
        step = (end - start) / 64
        midY = 31.5 + (top + bottom) * 32
        opening = bottom - top
        let center = (start + end) / 2
        let along = (end - start) / width
        boundary = points.map {
            ImagePoint(simd_dot($0 - center, along), simd_dot($0 - center, normal)) * (64 / width)
                + ImagePoint(47.5, 31.5)
        }
    }

    func source(_ x: Double, _ y: Double) -> ImagePoint {
        middle + step * (x - 47.5) + ImagePoint(-step.y, step.x) * (y - 31.5)
    }

    func patch(_ image: CGImage) -> IrisPatch? {
        for x in [-0.5, 95.5] {
            for y in [-0.5, 63.5] {
                let p = source(x, y)
                guard p.x >= 0, p.y >= 0, p.x <= Double(image.width), p.y <= Double(image.height) else { return nil }
            }
        }
        guard
            let context = CGContext(
                data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 96,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        // Both drawing spaces have an upward Y axis. The first byte is the top left pixel.
        let origin = source(-0.5, 63.5)
        let transform = CGAffineTransform(
            a: step.x, b: -step.y, c: step.y, d: step.x,
            tx: origin.x, ty: Double(image.height) - origin.y)
        context.concatenate(transform.inverted())
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        let bytes = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 96 * 64)
        return IrisPatch(
            pixels: Array(bytes), opening: opening, midY: midY, contour: boundary, sourceWidth: simd_length(step) * 64)
    }
}

struct IrisMark: Encodable, Sendable {
    let reading: IrisReading
    var center: CGPoint?
    var radius: Double?
    var normalized: ImagePoint?
    var region: CGRect?

    init(_ reading: IrisReading, geometry: IrisGeometry?, warp: Normalization?) {
        self.reading = reading
        guard let geometry else { return }
        let width = simd_length(geometry.step) * 96
        region = CGRect(
            x: geometry.middle.x - width / 2, y: geometry.middle.y - width / 3,
            width: width, height: width * 2 / 3)
        guard let fit = reading.fit else { return }
        let p = geometry.source(fit.x, fit.y)
        center = CGPoint(x: p.x, y: p.y)
        radius = simd_length(geometry.step) * fit.radius
        normalized = try? warp?.project(p)
    }
}

struct IrisFrame: Encodable, Sendable {
    let right: IrisMark
    let left: IrisMark
    let phase: BlinkPhase
    var head: [Double]?
}

struct PlayerIris {
    struct Timing {
        let index: Int
        let time: Double
        let reset: Bool
    }

    private var tracking = IrisTracking(input: .vision)

    mutating func process(_ image: CGImage, eyes: [[CGPoint]], index: Int, timeline: PlayerTimeline) -> IrisFrame {
        process(
            image, eyes: eyes,
            timing: Timing(index: index, time: timeline.elapsed(index), reset: timeline.gaps.contains(index)),
            camera: timeline.calibratedCamera)
    }

    mutating func process(
        _ image: CGImage, eyes: [[CGPoint]], timing: Timing, camera: NormalizationCamera?
    ) -> IrisFrame {
        let lens = camera ?? NormalizationCamera.estimate(width: image.width, height: image.height)
        var warp: Normalization?
        var right: IrisGeometry?
        var left: IrisGeometry?
        if let anchors = try? EyeAnchors(contours: eyes),
            let transform = try? Normalization(camera: lens, anchors: anchors, region: .eyes)
        {
            warp = transform
            let axis = simd_normalize(anchors.second - anchors.first)
            for contour in eyes {
                guard let geometry = IrisGeometry(contour, axis: axis) else { continue }
                if simd_distance(geometry.middle, anchors.first) < anchors.span / 2 {
                    right = geometry
                } else {
                    left = geometry
                }
            }
        }
        let pair = tracking.update(
            right: right?.patch(image), left: left?.patch(image),
            index: timing.index, time: timing.time, reset: timing.reset)
        return IrisFrame(
            right: IrisMark(pair.right, geometry: right, warp: warp),
            left: IrisMark(pair.left, geometry: left, warp: warp), phase: pair.phase)
    }
}
