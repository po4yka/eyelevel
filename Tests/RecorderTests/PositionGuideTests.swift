import CoreGraphics
import Foundation
import SwiftUI
import Testing

struct PositionGuideTests {
    private let size = CGSize(width: 1280, height: 720)
    private let center = CGRect(x: 480, y: 160, width: 320, height: 400)

    private func guide(
        _ box: CGRect?, faces: Int = 1, yaw: Double = 0, front: Bool = true,
        reference: PositionGuide.Reference? = nil
    ) -> PositionGuide {
        PositionGuide(
            size: size, faces: faces, box: box, head: .init(yaw: yaw, pitch: 0, roll: 0),
            reference: reference, front: front)
    }

    @Test func directionsInSourceCoordinates() {
        #expect(guide(nil, faces: 0).cue == .missing)
        #expect(guide(center, faces: 2).face == nil)
        #expect(guide(center, faces: 2).cue == .multiple)
        #expect(guide(.zero).cue == .missing)
        #expect(guide(center).cue == .aligned)
        #expect(guide(center.offsetBy(dx: 110, dy: 0)).cue == .left)
        #expect(guide(center.offsetBy(dx: -110, dy: 0)).cue == .right)
        #expect(guide(center.offsetBy(dx: 0, dy: 90)).cue == .up)
        #expect(guide(center.offsetBy(dx: 0, dy: -90)).cue == .down)
        #expect(guide(center.insetBy(dx: 90, dy: 110)).cue == .closer)
        #expect(guide(center.insetBy(dx: -80, dy: -100)).cue == .farther)
        let clipped = guide(center.insetBy(dx: -120, dy: -165))
        #expect(!clipped.canPin && clipped.cue == .clipped)
        let scaled = PositionGuide(
            size: CGSize(width: 1920, height: 1080), faces: 1,
            box: center.applying(.init(scaleX: 1.5, y: 1.5)), head: nil, reference: nil, front: true)
        #expect(scaled.cue == .aligned)
        #expect(abs(scaled.target.height / guide(center).target.height - 1.5) < 0.001)
    }

    @Test func angledSetup() {
        let side = center.offsetBy(dx: 170, dy: 10)
        let anchor = PositionGuide.Reference(box: side, head: HeadReading(yaw: 30, pitch: 0, roll: 0))
        #expect(guide(center, yaw: 30).cue == .level)
        #expect(guide(center, yaw: 30, front: false).cue == .aligned)
        #expect(guide(side, yaw: 30, front: false, reference: anchor).cue == .aligned)
        #expect(guide(side, yaw: 0, front: false, reference: anchor).cue == .level)
        #expect(guide(center, yaw: 30, front: false, reference: anchor).cue == .right)
        var setup = RecordingSetup(plan: SessionPlan(), cameraID: "test", format: "1280x720:1")
        let identity = PositionGuide.Setup(setup)
        setup.plan.name = .head
        #expect(PositionGuide.Setup(setup) == identity)
        setup.position = "above"
        #expect(PositionGuide.Setup(setup) != identity)
        setup.position = ""
        setup.format = "1920x1080:1"
        #expect(PositionGuide.Setup(setup) != identity)
    }

    @Test func requireContinuousHold() {
        var hold = PositionHold()
        let head = HeadReading(yaw: 10, pitch: 0, roll: 0)
        #expect(hold.update(center, head: head, at: 0) == 0)
        #expect(hold.update(center, head: head, at: 0.25) > 0)
        #expect(hold.update(center, head: head, at: 0.5) < 1)
        #expect(hold.update(center, head: head, at: 0.75) == 1)
        #expect(hold.update(center, head: .init(yaw: 18, pitch: 0, roll: 0), at: 0.9) == 0)
        #expect(hold.update(center, head: head, at: 1) == 0)
        #expect(hold.update(center, head: head, at: 1.6) == 0)
        #expect(hold.update(center.offsetBy(dx: 30, dy: 0), head: head, at: 1.8) == 0)
        #expect(hold.update(nil, head: nil, at: 2) == 0)
        #expect(hold.update(center, head: head, at: 2.1) == 0)
        #expect(hold.update(center, head: head, at: 2) == 0)
    }
}

extension PositionGuideTests {
    private func sample() throws -> PreviewFrame {
        let context = try #require(
            CGContext(
                data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: 720)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(red: 0.13, green: 0.2, blue: 0.29, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let face = center.offsetBy(dx: -200, dy: 0)
        context.setFillColor(red: 0.38, green: 0.48, blue: 0.59, alpha: 1)
        context.fillEllipse(in: face)
        context.fillEllipse(in: CGRect(x: 100, y: 575, width: 680, height: 330))
        let eyes = [370, 510].map { x in
            context.setFillColor(gray: 0.9, alpha: 1)
            context.fillEllipse(in: CGRect(x: x - 32, y: 311, width: 64, height: 28))
            context.setFillColor(gray: 0.12, alpha: 1)
            context.fillEllipse(in: CGRect(x: x - 14, y: 311, width: 28, height: 28))
            return [
                CGPoint(x: x - 32, y: 325), CGPoint(x: x, y: 311), CGPoint(x: x + 32, y: 325), CGPoint(x: x, y: 339),
            ]
        }
        var cadence = PreviewCadence()
        for i in 0...30 { cadence.observe(Double(i) / 30) }
        let frame = PreviewFrame(
            image: try #require(context.makeImage()), faces: 1, faceBox: face, hold: 1,
            head: .init(yaw: 20, pitch: 1, roll: 2), cadence: cadence, effects: [:], time: 10)
        var analysis = PreviewAnalysis()
        return analysis.analyze(frame, contours: eyes)
    }

    @Test func guidanceIsSeparateFromConsent() throws {
        var frame = try sample()
        #expect(frame.canStart(at: 10.1))
        #expect(frame.guide(reference: nil, position: "left").cue == .right)
        let reference = try #require(frame.positionReference(at: 10.1))
        #expect(reference.eyes == [CGPoint(x: 370, y: 325), CGPoint(x: 510, y: 325)])
        #expect(frame.guide(reference: reference, position: "left").cue == .aligned)
        #expect(frame.positionReference(at: 11) == nil)
        #expect(!frame.canStart(at: 11))
        frame.hold = 0
        #expect(frame.canStart(at: 10.1))
        #expect(frame.positionReference(at: 10.1) == nil)
        frame.hold = 1
        frame.left = nil
        #expect(frame.positionReference(at: 10.1) == nil)
        #expect(!frame.canStart(at: 10.1))
    }

    @Test @MainActor func renderGuide() throws {
        let frame = try sample()
        let setup = RecordingSetup(
            plan: .init(), cameraID: "", format: "", position: "left", lighting: "lamp", distance: "600")
        for width in [540, 900] {
            let reference = width == 540 ? nil : frame.positionReference(at: 10.1)
            let content = PositionView(frame: frame, setup: setup, reference: reference, pin: {}, reset: {})
                .padding().frame(width: CGFloat(width)).background(Color(nsColor: .windowBackgroundColor))
            let renderer = ImageRenderer(content: content)
            let image = try #require(renderer.cgImage)
            #expect(image.width == width && image.height > 180)
        }
    }
}
