import CoreGraphics

/// The size of the eyes in one frame, in pixels of that frame.
struct EyeSize: Equatable {
    /// The mean width of the two eyes: the longest distance between two points of an eye outline.
    let eyeWidth: Double
    /// The distance between the centers of the pupils.
    let pupilDistance: Double
    /// The box that contains the two eye outlines. Its sides are parallel to the sides of the frame.
    let box: CGSize

    /// Nil when an eye outline has less than two points.
    init?(leftEye: [CGPoint], rightEye: [CGPoint], leftPupil: CGPoint, rightPupil: CGPoint) {
        guard let left = Self.width(of: leftEye), let right = Self.width(of: rightEye) else { return nil }
        let points = leftEye + rightEye
        let (horizontal, vertical) = (points.map(\.x), points.map(\.y))
        eyeWidth = (left + right) / 2
        pupilDistance = hypot(leftPupil.x - rightPupil.x, leftPupil.y - rightPupil.y)
        box = CGSize(
            width: (horizontal.max() ?? 0) - (horizontal.min() ?? 0),
            height: (vertical.max() ?? 0) - (vertical.min() ?? 0))
    }

    // The longest distance does not change with the roll of the head.
    private static func width(of outline: [CGPoint]) -> Double? {
        guard outline.count > 1 else { return nil }
        return outline.flatMap { first in outline.map { hypot(first.x - $0.x, first.y - $0.y) } }.max()
    }
}
