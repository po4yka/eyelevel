import CoreGraphics
import Foundation
import Testing

struct DetectorComparisonTests {
    @Test func matchPupilsByImageSide() {
        let a = CGPoint(x: 100, y: 60)
        let b = CGPoint(x: 160, y: 62)
        let point = ImagePoint(101, 60)
        #expect(DetectorEye.pupil([b, a], near: point, span: 60) == a)
        #expect(DetectorEye.pupil([b], near: point, span: 60) == nil)
        #expect(DetectorEye.pupil([a, a], near: point, span: 60) == nil)
        #expect(DetectorEye.pupil([CGPoint(x: 131, y: 60)], near: point, span: 60) == nil)
    }

    @Test func agreementAndCoverage() throws {
        let a = DetectorEye(anchor: .zero, pupil: .zero, tracked: .zero, iris: CGPoint(x: 3, y: 4))
        let b = DetectorEye(anchor: .zero, tracked: CGPoint(x: 0, y: 7), iris: .zero)
        let samples = [
            DetectorSample(index: 5, right: a, left: b, phase: .acquired),
            DetectorSample(index: 6, right: b, left: a, phase: .tracked),
            DetectorSample(index: 7, right: a, left: b, phase: .reacquired),
            DetectorSample(
                index: 8, right: DetectorEye(pupil: .zero, iris: CGPoint(x: 8, y: 0)), left: .init(), phase: .lost),
        ]
        let scan = DetectorScan(range: 5...8, samples: samples)
        #expect(scan.sample(at: 4) == nil)
        #expect(scan.sample(at: 9) == nil)
        #expect(scan.sample(at: 6)?.phase == .tracked)
        #expect(scan.losses(.iris) == [5, 6, 7])
        #expect(scan.losses(.anchors) == [8])
        let anchors = scan.results(.anchors)[0]
        #expect(anchors.seeds == 2 && anchors.paired == 1)
        #expect(anchors.median == 7 && anchors.missing == 8)
        let iris = scan.results(.iris)[0]
        #expect(iris.first == 3 && iris.second == 4 && iris.paired == 3)
        #expect(iris.median == 5 && iris.p95 == 8)
        #expect(iris.worst == 8 && iris.missing == 6)
        #expect(scan.results(.iris)[1].paired == 1)
        let ref = DetectorReference([(a, .zero), (b, .zero), (.init(), .zero)])
        #expect(ref.labelCount == 3 && ref.pupilCount == 1 && ref.irisCount == 2)
        #expect(ref.irisMedian == 0 && ref.pupilMedian == 0)
    }

    @Test func compareSourceCoordinates() throws {
        func contour(_ x: Int) -> [CGPoint] {
            [CGPoint(x: x - 10, y: 24), CGPoint(x: x, y: 20), CGPoint(x: x + 10, y: 24), CGPoint(x: x, y: 28)]
        }
        let marks = DetectorLandmarks(faces: 1, eyes: [contour(100), contour(40)], pupils: [CGPoint(x: 43, y: 28)])
        let fit = IrisFit(x: 47.5, y: 31.5, radius: 10, quality: 0.9)
        let right = IrisMark(
            IrisReading(state: .visible, fit: fit), geometry: IrisGeometry(contour(40), axis: ImagePoint(1, 0)),
            warp: nil)
        let left = IrisMark(IrisReading(state: .missing), geometry: nil, warp: nil)
        let report = TrackingReport(
            phase: .tracked, vision: false, measured: [ImagePoint(40, 26), ImagePoint(100, 24)])
        let sample = marks.sample(index: 0, iris: IrisFrame(right: right, left: left, phase: .open), report: report)
        #expect(sample.right.distance(.iris) == 5)
        #expect(sample.left.distance(.iris) == nil)
        #expect(sample.right.distance(.anchors) == 2)
        #expect(sample.left.distance(.anchors) == 0)
        let label = try PlayerLabel(row: [
            "gap_before": "False", "blink_id": "0", "horizontal": "near", "vertical": "up",
            "left_valid": "False", "left_iris_reliable": "False", "right_valid": "True", "right_x0": "20",
            "right_y0": "12", "right_x1": "54", "right_y1": "40",
            "right_iris_x": "40", "right_iris_y": "24", "right_iris_diameter_px": "16", "right_iris_reliable": "True",
        ])
        let scan = DetectorScan(range: 0...0, samples: [sample], labels: [label])
        let ref = try #require(scan.results(.iris)[0].reference)
        #expect(ref.labelCount == 1 && ref.pupilMedian == 5 && ref.irisMedian == 0)
        #expect(scan.results(.iris)[1].reference?.labelCount == 0)
    }

    @Test @MainActor func scanAndReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let group = data.appendingPathComponent("rig")
        try SyntheticRig.write(to: group)
        let model = PlayerModel()
        defer { model.close() }
        model.select(.detectors)
        let url = group.appendingPathComponent("a", isDirectory: true)
        model.open(url)
        try await wait(model) { model.frame?.comparison != nil }
        model.lower = 3
        model.upper = 5
        model.scanDetectors()
        try await wait(model) { model.comparisonScan != nil }
        let scan = try #require(model.comparisonScan)
        #expect(scan.range == 3...5)
        #expect(scan.results(.iris)[0].median == nil)
        #expect(scan.results(.anchors)[1].missing == 3)
        model.seek(4)
        try await wait(model) { model.frame?.comparison?.index == 4 }
        #expect(model.frame?.comparison?.visionMS == scan.sample(at: 4)?.visionMS)
        model.lower = 0
        model.upper = 15
        model.scanDetectors()
        try await wait(model) { model.scanProgress != nil }
        model.cancelScan()
        try await wait(model) { model.scanProgress == nil }
        #expect(model.comparisonScan?.range == 3...5)
        model.open(url)
        #expect(model.comparisonScan == nil)
    }

    @MainActor private func wait(_ model: PlayerModel, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !ready() {
            if let message = model.error { throw LocalFailure(message) }
            guard ContinuousClock.now < deadline else { throw LocalFailure("Comparison timeout.") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
