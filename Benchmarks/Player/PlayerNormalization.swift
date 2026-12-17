import CoreGraphics
import Foundation

struct NormalizationOptions: Equatable, Sendable {
    var stabilize = true
    var profile: URL?
}

struct AlignmentReport: Sendable {
    let warp: Normalization
    let measured: EyeAnchors
    let outline: [CGPoint]
    let coverage: Double
    let residual: Double
    let estimated: Bool

    var title: String {
        let name = warp.region == .eyes ? "Eyes" : "Face"
        let lens = estimated ? "estimated lens" : "profile"
        return String(format: "%@ · %@ · %.0f%% valid", name, lens, coverage * 100)
    }

    var details: String {
        String(format: "%.1f° roll   %.1f px span   %.2f px offset", measured.roll, measured.span, residual)
    }
}

struct PlayerNormalization {
    private var tracking = EyeTracking()
    private var renderer: NormalizedCrop?
    private var options: NormalizationOptions?
    private var camera: NormalizationCamera?

    mutating func reset() {
        tracking = EyeTracking()
        options = nil
        camera = nil
    }

    private mutating func lens(_ image: CGImage, request: Request) throws -> NormalizationCamera {
        let settings = request.options
        if options != settings { reset() }
        if let camera {
            try camera.validate(width: image.width, height: image.height)
            return camera
        }
        let value: NormalizationCamera
        if let profile = request.timeline.calibratedCamera {
            guard settings.profile == nil else { throw GeometryFailure.camera }
            value = profile
        } else if let url = settings.profile {
            try PlayerFiles.regular(url)
            let bytes = try CameraMetadata.readFile(url)
            if let mode = request.timeline.metadata?.mode {
                guard let text = String(data: bytes, encoding: .utf8) else { throw GeometryFailure.camera }
                try LensProfile.check(text, mode: mode)
            }
            value = try JSONDecoder().decode(NormalizationCamera.self, from: bytes)
        } else {
            value = .estimate(width: image.width, height: image.height)
        }
        try value.validate(width: image.width, height: image.height)
        options = settings
        camera = value
        return value
    }

    struct Request {
        let region: NormalizedRegion
        let options: NormalizationOptions
        let index: Int
        let timeline: PlayerTimeline
    }

    mutating func process(_ image: CGImage, contours: [[CGPoint]], request: Request) throws -> (
        CGImage, AlignmentReport
    ) {
        let lens = try lens(image, request: request)
        let measured = try EyeAnchors(contours: contours)
        try measured.validate(lens)
        let anchors = tracking.update(
            measured, index: request.index, time: request.timeline.elapsed(request.index),
            reset: !request.options.stabilize || request.timeline.gaps.contains(request.index))
        let warp = try Normalization(camera: lens, anchors: anchors, region: request.region)
        let projected = try EyeAnchors(first: warp.project(measured.first), second: warp.project(measured.second))
        let center = warp.region.center
        let half = ImagePoint(warp.region.separation / 2, 0)
        let offset = projected.offset(from: EyeAnchors(first: center - half, second: center + half))
        let outline = try warp.outline()
        let renderer = try renderer ?? NormalizedCrop()
        self.renderer = renderer
        let crop = try renderer.render(image, warp: warp)
        return (
            crop.image,
            AlignmentReport(
                warp: warp, measured: measured, outline: outline,
                coverage: crop.coverage, residual: offset,
                estimated: request.options.profile == nil && request.timeline.metadata?.profile == nil)
        )
    }
}
