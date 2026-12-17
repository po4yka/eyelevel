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
        (0..<1).contains(now - time) && blocker == nil
    }

    var uneven: Bool {
        guard let a = left?.quality.signal, let b = right?.quality.signal else { return false }
        return abs(a.mean - b.mean) > 42
    }
}

struct PreviewAnalysis {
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
