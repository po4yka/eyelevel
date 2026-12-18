import CoreImage
import Vision
import simd

struct PreviewEye: Sendable {
    let crop: CGImage
    let box: CGRect
    let width: Double
    let quality: EyeReliability

    init?(_ geometry: IrisGeometry, patch: IrisPatch?, reading: IrisReading, image: CGImage) {
        guard let patch, let width = patch.sourceWidth else { return nil }
        let middle = geometry.middle
        box = CGRect(x: middle.x - width * 0.75, y: middle.y - width / 2, width: width * 1.5, height: width)
        guard let crop = image.cropping(to: box) else { return nil }
        self.crop = crop
        self.width = width
        quality = EyeReliability(signal: EyeSignal(patch), reading: reading, previous: nil)
    }

    var advice: String? {
        if quality.faults.contains(.dark) { return "Add light in front of your face." }
        if quality.faults.contains(.bright) { return "Reduce glare on this eye." }
        if !quality.faults.isEmpty { return "Improve eye contrast." }
        if quality.warnings.contains(.blur) { return "Check focus and hold still." }
        if !quality.irisValid { return "Check that the iris is visible." }
        return nil
    }
}

struct PreviewFrame: Sendable {
    let image: CGImage
    let faces: Int
    var lighting: LightingSample?
    var faceBox: CGRect?
    var hold = 0.0
    var head: HeadReading?
    var right: PreviewEye?
    var left: PreviewEye?
    let cadence: PreviewCadence
    let effects: [String: Bool]
    let time: Double

    var blocker: String? {
        if effects["centerStage"] == true { return "Turn off Center Stage in the macOS video menu." }
        if !cadence.stable { return "Wait for a stable 30 fps. Close other camera apps if needed." }
        if faces > 1 { return "Only one person can be in the frame." }
        if faces == 0 {
            switch PlayerReliability.sceneIssue(image) {
            case .darkScene: return "Too dark. Add light or uncover the lens."
            case .brightScene: return "Too bright. Reduce the light."
            default: return "Move your face into the frame."
            }
        }
        if left == nil || right == nil { return "Face the camera and move closer until both eyes are in view." }
        if left?.quality.faults.isEmpty != true || right?.quality.faults.isEmpty != true {
            return "Check the light and contrast on both eyes."
        }
        return nil
    }

    var needsReview: Bool {
        uneven || left?.advice != nil || right?.advice != nil
    }

    func canStart(at now: Double) -> Bool {
        fresh(at: now) && blocker == nil
    }

    var uneven: Bool {
        guard let a = left?.quality.signal, let b = right?.quality.signal else { return false }
        return abs(a.mean - b.mean) > 42
    }
}

struct PreviewAnalysis {
    private var history = LightingHistory()
    private var tracking = IrisTracking(input: .vision)
    private var index = 0

    mutating func analyze(_ input: PreviewFrame, contours: [[CGPoint]]) -> PreviewFrame {
        var frame = input
        let image = input.image
        guard input.faces == 1, contours.count == 2, let anchors = try? EyeAnchors(contours: contours) else {
            tracking = IrisTracking(input: .vision)
            return frame
        }
        let axis = simd_normalize(anchors.second - anchors.first)
        let eyes = contours.compactMap { IrisGeometry($0, axis: axis) }.sorted { $0.middle.x < $1.middle.x }
        guard eyes.count == 2 else {
            tracking = IrisTracking(input: .vision)
            return frame
        }
        let a = eyes[0].patch(image)
        let b = eyes[1].patch(image)
        let pair = tracking.update(right: a, left: b, index: index, time: input.time, reset: !input.cadence.stable)
        index += 1
        frame.right = PreviewEye(eyes[0], patch: a, reading: pair.right, image: image)
        frame.left = PreviewEye(eyes[1], patch: b, reading: pair.left, image: image)
        return frame
    }
}

struct HeadReading: Sendable {
    let yaw, pitch, roll: Double

    init?(yaw: Double, pitch: Double, roll: Double) {
        guard [yaw, pitch, roll].allSatisfy({ $0.isFinite && abs($0) <= 180 }) else { return nil }
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }

    var description: String {
        String(format: "Yaw %.1f° · Pitch %.1f° · Roll %.1f°", yaw, pitch, roll)
    }

    /// Compare the movement axis with the instruction. The sign depends on the camera orientation.
    func advice(for pose: ScenarioStep.Pose, relativeTo reference: Self?) -> String? {
        let horizontal = abs(yaw - (reference?.yaw ?? 0))
        let vertical = abs(pitch - (reference?.pitch ?? 0))
        switch pose {
        case .natural: return nil
        case .level:
            return max(horizontal, vertical, abs(roll - (reference?.roll ?? 0))) > 15
                ? "Check the neutral head position." : nil
        case .left, .right: return horizontal < 5 || horizontal < vertical ? "Check the horizontal turn." : nil
        case .up, .down: return vertical < 5 || vertical < horizontal ? "Check the vertical tilt." : nil
        }
    }
}

extension PreviewAnalysis {
    mutating func inspect(_ frame: PreviewFrame, faces: [FaceObservation]) -> PreviewFrame {
        var value = frame
        let size = CGSize(width: frame.image.width, height: frame.image.height)
        let eyes = [faces.first?.landmarks?.rightEye, faces.first?.landmarks?.leftEye].compactMap {
            $0?.pointsInImageCoordinates(size, origin: .upperLeft)
        }
        if faces.count == 1, let face = faces.first {
            value.faceBox = face.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            value.head = HeadReading(
                yaw: face.yaw.converted(to: .degrees).value,
                pitch: face.pitch.converted(to: .degrees).value,
                roll: face.roll.converted(to: .degrees).value)
        }
        value = analyze(value, contours: eyes)
        if var light = LightingSample(
            frame.image, face: value.faceBox, left: value.left?.quality.signal,
            right: value.right?.quality.signal)
        {
            history.observe(&light, at: frame.time)
            value.lighting = light
        }
        return value
    }
}

extension PreviewFrame {
    var exposure: String? {
        guard let a = left?.quality.signal, let b = right?.quality.signal else { return nil }
        return AppText.format(
            "Eye brightness %.0f / %.0f of 255 · Detail %.1f / %.1f · Clipped dark %.1f%% · Bright %.1f%%",
            a.mean, b.mean, a.detail, b.detail, max(a.dark, b.dark) * 100, max(a.bright, b.bright) * 100)
    }
}
