import CoreGraphics
import Testing

struct EyeSizeTests {
    @Test("Eye width, pupil distance, and box of two outlines")
    func size() throws {
        let left = [CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 16), CGPoint(x: 30, y: 20), CGPoint(x: 20, y: 24)]
        let right = left.map { CGPoint(x: $0.x + 50, y: $0.y + 2) }
        let size = try #require(
            EyeSize(
                leftEye: left, rightEye: right, leftPupil: CGPoint(x: 20, y: 20), rightPupil: CGPoint(x: 70, y: 20)))
        #expect(size.eyeWidth == 20)
        #expect(size.pupilDistance == 50)
        #expect(size.box == CGSize(width: 70, height: 10))
    }

    @Test("The eye width does not change with the roll of the head")
    func roll() throws {
        // An eye of width 10 on a line of 45 degrees.
        let eye = [CGPoint(x: 0, y: 0), CGPoint(x: 10 / 2.0.squareRoot(), y: 10 / 2.0.squareRoot())]
        let size = try #require(EyeSize(leftEye: eye, rightEye: eye, leftPupil: .zero, rightPupil: .zero))
        #expect(abs(size.eyeWidth - 10) < 1e-9)
    }

    @Test("No size for an outline of one point")
    func noOutline() {
        #expect(EyeSize(leftEye: [.zero], rightEye: [.zero, .zero], leftPupil: .zero, rightPupil: .zero) == nil)
    }
}
