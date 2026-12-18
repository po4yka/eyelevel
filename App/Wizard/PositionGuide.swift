import Foundation

/// Image coordinates only. A change of apparent size is not a distance measurement.
struct PositionGuide: Sendable {
    enum Cue: Equatable {
        case missing, multiple, clipped, closer, farther, left, right, up, down, level, aligned

        var message: String {
            switch self {
            case .missing: "Bring your face into the outline"
            case .multiple: "Keep only one person in view"
            case .clipped: "Move back until your whole face is visible"
            case .closer: "Face looks small · move closer if the setup allows"
            case .farther: "Face looks large · move back if the setup allows"
            case .left: "Move toward the left edge of the preview"
            case .right: "Move toward the right edge of the preview"
            case .up: "Move up in the preview"
            case .down: "Move down in the preview"
            case .level: "Check your head angle"
            case .aligned: "Framing matches the guide"
            }
        }

        var symbol: String {
            switch self {
            case .left: "arrow.left"
            case .right: "arrow.right"
            case .up: "arrow.up"
            case .down: "arrow.down"
            case .closer: "plus.magnifyingglass"
            case .farther, .clipped: "minus.magnifyingglass"
            case .level: "angle"
            case .aligned: "checkmark.circle.fill"
            case .missing, .multiple: "person.crop.rectangle"
            }
        }
    }

    struct Reference: Sendable {
        let box: CGRect
        let head: HeadReading?
        var eyes: [CGPoint] = []
    }

    struct Setup: Equatable {
        let camera, format, zoom, position, distance, light: String
        let placement: CameraPlacement?
        let profile: UUID?
        let root: URL?

        init(_ setup: RecordingSetup) {
            camera = setup.cameraID
            format = setup.format
            zoom = setup.zoom
            position = setup.position
            placement = setup.placement
            distance = setup.distance
            light = setup.lighting
            profile = setup.collectionID
            root = setup.root
        }
    }

    let face: CGRect?
    let target: CGRect
    let cue: Cue
    let angleCheck: Bool
    let canPin: Bool

    init(size: CGSize, faces: Int, box: CGRect?, head: HeadReading?, reference: Reference?, front: Bool) {
        let height = size.height * 0.54
        let width = min(size.width * 0.8, height * 0.8)
        target =
            reference?.box
            ?? CGRect(
                x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
        angleCheck = reference == nil ? front : reference?.head != nil
        guard faces == 1, let box, box.width > 0, box.height > 0,
            [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite)
        else {
            face = nil
            cue = faces > 1 ? .multiple : .missing
            canPin = false
            return
        }
        face = box
        let margin = size.height * 0.025
        canPin = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin).contains(box)
        let dx = (target.midX - box.midX) / size.width
        let dy = (target.midY - box.midY) / size.height
        let scale = box.height / target.height
        let tolerance = reference == nil ? 0.07 : 0.035
        if !canPin && (box.width > size.width * 0.9 || box.height > size.height * 0.9) {
            cue = .clipped
        } else if abs(dx) > tolerance && abs(dx) >= abs(dy) {
            cue = dx > 0 ? .right : .left
        } else if abs(dy) > tolerance {
            cue = dy > 0 ? .down : .up
        } else if !canPin {
            cue = .clipped
        } else if scale < (reference == nil ? 0.72 : 0.88) {
            cue = .closer
        } else if scale > (reference == nil ? 1.35 : 1.12) {
            cue = .farther
        } else if angleCheck && head?.advice(for: .level, relativeTo: reference?.head) != nil {
            cue = .level
        } else {
            cue = .aligned
        }
    }
}

/// Compare with the first sample of a hold, so slow drift also resets the timer.
struct PositionHold {
    private var anchor: CGRect?
    private var pose: HeadReading?
    private var start = 0.0
    private var previous = 0.0

    mutating func update(_ box: CGRect?, head: HeadReading?, at time: Double) -> Double {
        guard let box, box.height > 0, time.isFinite else {
            anchor = nil
            return 0
        }
        defer { previous = time }
        guard let anchor, steady(head), time > previous, time - previous < 0.4,
            hypot(anchor.midX - box.midX, anchor.midY - box.midY) < anchor.height * 0.05,
            abs(box.height - anchor.height) < anchor.height * 0.08
        else {
            self.anchor = box
            pose = head
            start = time
            return 0
        }
        return min(1, (time - start) / 0.75)
    }

    private func steady(_ head: HeadReading?) -> Bool {
        guard let head, let pose else { return head == nil && pose == nil }
        return max(abs(head.yaw - pose.yaw), abs(head.pitch - pose.pitch), abs(head.roll - pose.roll)) < 5
    }
}

extension PreviewFrame {
    func guide(reference: PositionGuide.Reference?, position: String) -> PositionGuide {
        PositionGuide(
            size: CGSize(width: image.width, height: image.height), faces: faces, box: faceBox,
            head: head, reference: reference, front: position.isEmpty || position.lowercased() == "front")
    }

    func positionReference(at now: Double) -> PositionGuide.Reference? {
        guard hold == 1, canStart(at: now), let faceBox,
            guide(reference: nil, position: "").canPin
        else { return nil }
        let centers = [right, left].compactMap { $0 }.map { CGPoint(x: $0.box.midX, y: $0.box.midY) }
        return .init(box: faceBox, head: head, eyes: centers)
    }

    func fresh(at now: Double) -> Bool { (0..<1).contains(now - time) }
}
