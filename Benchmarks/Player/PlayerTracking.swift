import CoreGraphics
import Foundation
import Vision

/// The player serializes calls. Retain two small crops and one pending Vision request.
final class PlayerTracking {
    struct Result {
        let report: TrackingReport
        var image: CGImage?
        var alignment: AlignmentReport?
    }

    private struct Reference {
        let index: Int
        let task: Task<[EyeAnchors], Error>
    }

    private struct Previous {
        let plane: EyePlane
        let crop: EyeAnchors
    }

    private var pending: Reference?
    private var trajectory = EyeTrajectory()
    private var recovery = TrackRecovery()
    private var previous: Previous?
    private var keyframe: Previous?
    private var keyTime = -Double.infinity
    private var needsMatch = false
    typealias Detector = @Sendable (CGImage, EyeAnchors?) async throws -> [EyeAnchors]
    private let detector: Detector

    init(detector: Detector? = nil) {
        self.detector = detector ?? Self.detect
    }

    private var renderer: NormalizedCrop?
    private var lastIndex: Int?
    private var lastTime: Double?
    private var camera: NormalizationCamera?
    private var checked = -Double.infinity

    deinit { pending?.task.cancel() }

    private nonisolated(nonsending) func discardReference() async {
        guard let reference = pending else { return }
        pending = nil
        reference.task.cancel()
        _ = await reference.task.result
    }

    nonisolated(nonsending) func reset() async {
        await discardReference()
        trajectory = EyeTrajectory()
        recovery = TrackRecovery()
        previous = nil
        keyframe = nil
        needsMatch = false
        lastIndex = nil
        lastTime = nil
        checked = -.infinity
    }

    private static func detect(_ image: CGImage, near prior: EyeAnchors?) async throws -> [EyeAnchors] {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let center = prior?.midpoint ?? ImagePoint(full.midX, full.midY)
        let size = prior.map { $0.span * 4 } ?? min(full.width, full.height) * 0.8
        let region = CGRect(x: center.x - size / 2, y: center.y - size * 0.43, width: size, height: size)
            .integral.intersection(full)
        if prior == nil {
            let faces = try await candidates(image, origin: .zero)
            if !faces.isEmpty { return faces }
            try Task.checkCancellation()
        }
        guard let crop = image.cropping(to: region) else { return [] }
        let local = try await candidates(crop, origin: ImagePoint(region.minX, region.minY))
        guard let prior else { return local }
        // A much smaller background face cannot verify the selected track.
        return local.filter { $0.span >= 0.5 * prior.span }
    }

    private static func candidates(_ image: CGImage, origin: ImagePoint) async throws -> [EyeAnchors] {
        let observations = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
        let size = CGSize(width: image.width, height: image.height)
        return observations.compactMap { face in
            guard let marks = face.landmarks else { return nil }
            let contours = [marks.leftEye, marks.rightEye].compactMap {
                $0?.pointsInImageCoordinates(size, origin: .upperLeft)
            }
            guard let pair = try? EyeAnchors(contours: contours), pair.span >= 40,
                contours.allSatisfy({ IrisGeometry($0, axis: pair.second - pair.first) != nil })
            else { return nil }
            return pair.mapPoints { $0 + origin }
        }
    }

    nonisolated(nonsending) func process(_ image: CGImage, index: Int, timeline: PlayerTimeline) async throws -> Result
    {
        let time = timeline.elapsed(index)
        let lens = timeline.calibratedCamera ?? NormalizationCamera.estimate(width: image.width, height: image.height)
        let delta = time - (lastTime ?? time)
        if camera?.width != lens.width || camera?.height != lens.height || lastIndex != index - 1 {
            await reset()
        } else if delta <= 0 || delta > 0.1 || timeline.gaps.contains(index) {
            await discardReference()
            recovery = TrackRecovery()
            trajectory.lose()
            previous = nil
        }
        camera = lens
        lastIndex = index
        lastTime = time
        let request = Request(image: image, camera: lens, index: index, time: time)
        let vision = previous == nil || time - checked >= 0.25
        do {
            if previous == nil { return try await acquire(request) }
            return try await follow(request, vision: vision)
        } catch let loss as TrackLoss {
            return await lost(loss, vision: vision)
        } catch is GeometryFailure {
            return await lost(.outside, vision: vision)
        } catch {
            await reset()
            throw error
        }
    }

    private struct Request {
        let image: CGImage
        let camera: NormalizationCamera
        let index: Int
        let time: Double
    }

    private nonisolated(nonsending) func lost(_ reason: TrackLoss, vision: Bool) async -> Result {
        recovery.lost(at: lastTime)
        trajectory.lose()
        previous = nil
        keyframe = nil
        needsMatch = false
        await discardReference()
        return Result(report: TrackingReport(phase: .lost, vision: vision, reason: reason))
    }

    private nonisolated(nonsending) func acquire(_ request: Request) async throws -> Result {
        try Task.checkCancellation()
        let prior = trajectory.lastKnown
        let wide = prior != nil && recovery.requiresSearch(at: request.time)
        let faces = try await detector(request.image, wide ? nil : prior)
        try Task.checkCancellation()
        checked = request.time
        let anchors: EyeAnchors
        if wide {
            anchors = try recovery.confirm(faces, camera: request.camera)
        } else {
            anchors = try EyeTrajectory.select(faces, near: prior, camera: request.camera)
        }
        needsMatch = false
        let report = TrackingReport(phase: prior == nil ? .acquired : .reacquired, vision: true)
        let result = try render(request, prediction: anchors, report: report, correction: nil)
        recovery = TrackRecovery()
        return result
    }

    private nonisolated(nonsending) func follow(_ request: Request, vision: Bool) async throws -> Result {
        guard let prediction = trajectory.prediction(at: request.time) else { throw TrackLoss.missing }
        var correction: EyeAnchors?
        var report = TrackingReport(phase: .tracked, vision: vision)
        if let pending, request.index >= pending.index + 2 {
            self.pending = nil
            let faces = try await pending.task.value
            try Task.checkCancellation()
            needsMatch = faces.isEmpty
            if !needsMatch,
                let (delta, drift) = try trajectory.correction(faces, index: pending.index, camera: request.camera)
            {
                correction = delta
                report = TrackingReport(phase: .corrected, vision: vision, referenceIndex: pending.index, drift: drift)
            }
        }
        if vision && pending == nil {
            let image = request.image
            let detector = detector
            pending = Reference(
                index: request.index, task: Task.detached { try await detector(image, prediction) })
            checked = request.time
        }
        if needsMatch { report = TrackingReport(phase: .keyframe, vision: vision) }
        return try render(request, prediction: prediction, report: report, correction: correction)
    }

    /// A missed landmark observation requires an independent match to a confirmed crop.
    private func confirm(_ tracked: EyeAnchors, plane: EyePlane, time: Double) throws -> EyeAnchors {
        guard needsMatch else { return tracked }
        guard let keyframe, time - keyTime <= 3, let flow = keyframe.plane.flow(to: plane) else {
            throw TrackLoss.missing
        }
        let anchored = flow.apply(keyframe.crop)
        guard anchored.offset(from: tracked) <= 4 else { throw TrackLoss.drift }
        return anchored
    }

    private func render(_ request: Request, prediction: EyeAnchors, report: TrackingReport, correction: EyeAnchors?)
        throws -> Result
    {
        let warp = try Normalization(camera: request.camera, anchors: prediction, region: .eyes)
        let renderer = try renderer ?? NormalizedCrop()
        self.renderer = renderer
        let crop = try renderer.render(request.image, warp: warp)
        guard let plane = EyePlane(crop.image) else { throw TrackLoss.outside }
        var result = report
        var measured = prediction
        if let previous {
            guard let flow = previous.plane.flow(to: plane) else { throw TrackLoss.weak }
            let tracked = flow.apply(previous.crop)
            let current = try confirm(tracked, plane: plane, time: request.time)
            measured = try current.mapPoints(warp.source)
            if let correction { measured = measured.add(correction, scale: 1) }
            result.quality = flow.quality
            result.support = flow.support
        }
        try measured.validate(request.camera)
        let position = try measured.mapPoints(warp.project)
        let residual = position.offset(from: try prediction.mapPoints(warp.project))
        guard residual <= 16 else { throw TrackLoss.offset }
        let alignment = try AlignmentReport(
            warp: warp, measured: measured, outline: warp.outline(),
            coverage: crop.coverage, residual: residual, estimated: true)
        result.predicted = prediction.points
        result.measured = measured.points
        result.crop = position.points
        result.offset = residual
        self.previous = Previous(plane: plane, crop: position)
        if report.phase != .tracked && report.phase != .keyframe {
            keyTime = request.time
            keyframe = self.previous
        }
        trajectory.accept(measured, index: request.index, time: request.time)
        return Result(report: result, image: crop.image, alignment: alignment)
    }
}
