import CoreGraphics
import CoreVideo
import Foundation

/// Use one bitmap layout for the preview and the encoder. Core Graphics has a bottom-left origin.
struct VideoDrawing {
    let video: GazeVideo
    let options: GazeVideo.Options
    let size: CGSize
    private let display: CGRect
    private let camera: CGRect?
    private let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    init(video: GazeVideo, options: GazeVideo.Options) {
        self.video = video
        self.options = options
        let frame = video.current
        let screen = frame.display ?? (video.gaze?.screen == nil ? nil : frame.source)
        let aspect = video.aspect
        let sourceRatio = Double(frame.source.width) / Double(frame.source.height)
        let cameraOnly = video.gaze == nil && !video.hasDisplay
        let include = options.camera && video.gaze?.screen == nil && !cameraOnly
        let ratio = aspect + (include ? sourceRatio : 0)
        let height = min(max(360, Double(screen?.height ?? 720)), 2160, 3840 / ratio)
        func even(_ value: Double) -> Double { max(64, (value / 2).rounded() * 2) }
        size = CGSize(width: even(height * ratio), height: even(height))
        let split = size.width * aspect / ratio
        display = CGRect(x: 0, y: 0, width: split, height: size.height)
        camera =
            cameraOnly && options.camera
            ? display : include ? CGRect(x: split, y: 0, width: size.width - split, height: size.height) : nil
    }

    private func context(_ data: UnsafeMutableRawPointer?, stride: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: data, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: stride, space: space, bitmapInfo: bitmap)
        else { throw LocalFailure("Cannot allocate the video surface.") }
        return context
    }

    func preview(_ frame: PlayerFrame) throws -> CGImage {
        let target = try context(nil, stride: 0)
        try draw(frame, in: target)
        guard let image = target.makeImage() else { throw LocalFailure("Cannot render video preview.") }
        return image
    }

    func render(_ frame: PlayerFrame, pool: CVMutablePixelBuffer.Pool) throws -> CVReadOnlyPixelBuffer {
        let pixels = try pool.makeMutablePixelBuffer()
        try pixels.withUnsafeBuffer { buffer in
            guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                throw LocalFailure("Cannot lock the encoder frame.")
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw LocalFailure("Missing frame storage.") }
            try draw(frame, in: context(base, stride: CVPixelBufferGetBytesPerRow(buffer)))
        }
        return CVReadOnlyPixelBuffer(pixels)
    }

    private func draw(_ frame: PlayerFrame, in context: CGContext) throws {
        context.setFillColor(red: 0.04, green: 0.08, blue: 0.15, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        if let camera { context.draw(frame.source, in: fit(frame.source, in: camera)) }
        let area = fit(aspect: video.aspect, in: display)
        if video.hasDisplay {
            guard let image = video.gaze?.screen == nil ? frame.display : frame.source else {
                throw LocalFailure("The synchronized display frame is missing.")
            }
            context.draw(image, in: fit(image, in: display))
        }
        guard let sample = video.snapshot(frame.index, options: options), let last = sample.points.last else { return }
        context.clip(to: area)
        if options.heat && sample.history.count > 1 {
            let trace = GazeTrace(sample.history, eye: options.eye)
            let heat = GazeHeat(trace, aspect: video.aspect, radius: options.radius)
            if let image = heat.image(transparent: true) {
                context.setAlpha(options.opacity)
                context.interpolationQuality = .high
                context.draw(image, in: area)
                context.setAlpha(1)
            }
        }
        drawMarks(sample, last: last, area: area, context: context)
    }

    private func fit(_ image: CGImage, in rect: CGRect) -> CGRect {
        fit(aspect: Double(image.width) / Double(image.height), in: rect)
    }

    private func fit(aspect: Double, in rect: CGRect) -> CGRect {
        let width = min(rect.width, rect.height * aspect)
        return CGRect(
            x: rect.midX - width / 2, y: rect.midY - width / aspect / 2,
            width: width, height: width / aspect)
    }

    private func drawMarks(_ sample: PlayerGaze.Snapshot, last: CGPoint, area: CGRect, context: CGContext) {
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: area.minX + p.x * area.width, y: area.maxY - p.y * area.height)
        }
        let unit = max(0.7, min(area.width, area.height) / 540)
        func circle(_ p: CGPoint, radius: Double) -> CGRect {
            CGRect(origin: point(p), size: .zero).insetBy(dx: -radius * unit, dy: -radius * unit)
        }
        if options.path { stroke(sample.points.map(point), in: context, unit: unit) }
        if options.fixations {
            for item in sample.circles {
                let ring = circle(item.center, radius: min(34, 9 + 18 * sqrt(item.seconds)))
                context.setFillColor(red: 0.25, green: 1, blue: 0.78, alpha: item.active ? 0.28 : 0.1)
                context.fillEllipse(in: ring)
                context.setStrokeColor(gray: 0, alpha: 0.7)
                context.setLineWidth(4 * unit)
                context.strokeEllipse(in: ring)
                context.setStrokeColor(red: 0.25, green: 1, blue: 0.78, alpha: 1)
                context.setLineWidth((item.active ? 3 : 1.5) * unit)
                context.strokeEllipse(in: ring)
            }
        }
        if options.cursor {
            let dot = circle(last, radius: 5)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(4 * unit)
            context.strokeEllipse(in: dot)
            let saccade = sample.active?.kind == .saccade
            context.setFillColor(red: 1, green: saccade ? 0.2 : 0.87, blue: saccade ? 0.5 : 0, alpha: 1)
            context.fillEllipse(in: dot)
        }
    }

    private func stroke(_ points: [CGPoint], in context: CGContext, unit: CGFloat) {
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let path = CGMutablePath()
        path.addLines(between: points)
        context.setStrokeColor(gray: 0, alpha: 0.75)
        context.setLineWidth(4 * unit)
        context.addPath(path)
        context.strokePath()
        context.setStrokeColor(red: 0, green: 0.92, blue: 1, alpha: 1)
        context.setLineWidth(2 * unit)
        context.addPath(path)
        context.strokePath()
    }
}
