import CoreMedia
import Foundation
import Testing

struct LiveGazeTests {
    let session = UUID()

    private func profile(instrument: Bool = false, offset: Double = 0.5) throws -> GazeProfile {
        let eye = """
            {"frames":12,"fixations":4,"positions":4,"matrix":[[2,0],[0,3],[\(offset),0.5]]}
            """
        let json = """
            {"version":1,"session":"\(session)","camera":"\(CameraModeKey.key("test"))",
            "day":"2026-12-18","instrument":\(instrument),"settle":0.3,"timingMarginMs":0,
            "right":\(eye),"left":\(eye),"coverage":{"frames":12,"eligible":4,"positions":4}}
            """
        return try JSONDecoder().decode(GazeProfile.self, from: Data(json.utf8))
    }

    @Test func adaptiveSelection() throws {
        let face = CGRect(x: 32, y: 16, width: 64, height: 40)
        func light(_ value: CGFloat) throws -> GazeLight {
            let frame = try LightingTests().image(value)
            let sample = try #require(LightingSample(frame, face: face))
            return try #require(GazeLight(sample))
        }
        let dim = try light(0.25)
        let bright = try light(0.75)
        let base = try profile()
        let options = [
            GazeCandidate(profile: base, light: dim, label: "dim"),
            GazeCandidate(profile: try profile(offset: 0.2), light: bright, label: "bright"),
        ]
        var selection = GazeSelection()
        var tick = 0.0
        func read(_ value: GazeLight?) -> LiveGazeReading {
            tick += 0.04
            let result = selection.update(value, at: tick, candidates: options)
            let fit = IrisFit(x: 47.5, y: 23.5, radius: 10, quality: 0.8)
            let eye = IrisMark(IrisReading(state: .visible, fit: fit), geometry: nil, warp: nil)
            return LiveGazeReading(
                eyes: IrisFrame(right: eye, left: eye, phase: .open),
                profile: base, faces: 1, index: 1, timestamp: tick, selection: result)
        }
        for _ in 0..<5 { #expect(read(try light(0.5)).paired == nil) }
        #expect(read(nil).paired == nil)
        for sample in [bright, bright, dim, bright] { #expect(read(sample).paired == nil) }
        let selected = read(bright)
        #expect(selected.activeMap == "bright" && selected.paired?.x == 0.2)
        for _ in 0..<5 { _ = read(dim) }
        let drift = read(dim)
        #expect(drift.paired == nil && drift.activeMap == "bright")
        tick += 1
        for _ in 0..<4 { #expect(read(bright).paired == nil) }
        #expect(read(bright).paired == selected.paired)
    }

    @Test func headGeometry() throws {
        let eyes = [100, 200].map { x in
            [CGPoint(x: x - 20, y: 100), CGPoint(x: x, y: 94), CGPoint(x: x + 20, y: 100), CGPoint(x: x, y: 106)]
        }
        let nose = [CGPoint(x: 150, y: 140), CGPoint(x: 160, y: 140), CGPoint(x: 170, y: 140)]
        let size = CGSize(width: 400, height: 300)
        let head = try #require(DetectorLandmarks.geometry(eyes: eyes, nose: nose, size: size))
        #expect(head == [0.1, 0.4, 0.375, 1.0 / 3, log(0.25), 0])
        let shift = CGAffineTransform(translationX: 16, y: 12)
        let moved = try #require(
            DetectorLandmarks.geometry(
                eyes: eyes.map { $0.map { $0.applying(shift) } }, nose: nose.map { $0.applying(shift) }, size: size))
        #expect(moved.prefix(2) == head.prefix(2))
        #expect(moved[2] > head[2] && moved[3] > head[3])
        #expect(DetectorLandmarks.geometry(eyes: eyes, nose: [], size: size) == nil)
        #expect(DetectorLandmarks.geometry(eyes: [], nose: nose, size: size) == nil)
    }

    @Test func compensateMotion() throws {
        let eye = """
            {"frames":45,"fixations":45,"positions":9,
            "matrix":[[2,0],[0,2],[0.5,0.5],[2,0],[0,2],[1,0],[0,1],[1,0],[0,1]]}
            """
        let json = """
            {"version":2,"session":"\(session)","camera":"test","day":"2026-12-18",
            "instrument":false,"settle":0.3,"timingMarginMs":0,
            "head":{"low":[-1,-1,-1,-1,-1,-1],"high":[1,1,1,1,1,1]},
            "right":\(eye),"left":\(eye),"coverage":{"frames":45,"eligible":45,"positions":9}}
            """
        let map = try JSONDecoder().decode(GazeProfile.self, from: Data(json.utf8))
        func sample(_ head: [Double]?) -> LiveGazeReading {
            let iris = IrisFit(x: 39.5, y: 35.5, radius: 12, quality: 0.8)
            let mark = IrisMark(IrisReading(state: .visible, fit: iris), geometry: nil, warp: nil)
            let eyes = IrisFrame(right: mark, left: mark, phase: .open, head: head)
            return LiveGazeReading(eyes: eyes, profile: map, faces: 1, index: 1, timestamp: 3)
        }
        #expect(sample([0.125, -0.0625, 0, 0, 0, 0]).paired == CGPoint(x: 0.5, y: 0.5))
        #expect(sample([0, 0, 0.125, 0.125, 0.125, -0.25]).paired == CGPoint(x: 0.5, y: 0.5))
        #expect(sample(nil).right.point == nil)
        #expect(sample([0, 0, 0, 0, 0, 1.1]).paired == nil)
        #expect(sample([0, 0, 0, 0, 0, 0]).paired == CGPoint(x: 0.25, y: 0.625))
    }

    @Test func stabilizeAfterCalibration() throws {
        let map = try profile()
        var filter = GazeStabilizer(width: 1920, height: 1080, mode: .steady)
        func measure(_ x: Double, _ index: Int, phase: BlinkPhase = .open, reset: Bool = false) -> LiveGazeReading {
            let fit = IrisFit(x: x, y: 31.5, radius: 10, quality: 0.9)
            let mark = IrisMark(IrisReading(state: .visible, fit: fit), geometry: nil, warp: nil)
            return LiveGazeReading(
                eyes: IrisFrame(right: mark, left: mark, phase: phase), profile: map,
                faces: 1, index: index, timestamp: Double(index) / 30, reset: reset)
        }
        let first = measure(47.5, 0).stabilized(using: &filter)
        #expect(first.paired == CGPoint(x: 0.5, y: 0.5))
        let next = measure(48.5, 1)
        let filtered = next.stabilized(using: &filter)
        #expect(next.paired?.x == 0.53125)
        let x = try #require(filtered.paired?.x)
        #expect(x > 0.5 && x < 0.53125)
        #expect(measure(48.5, 2, phase: .closed).stabilized(using: &filter).paired == nil)
        let recovered = measure(48.25, 3)
        #expect(recovered.stabilized(using: &filter).paired == recovered.paired)
        let gap = measure(48, 4, reset: true)
        #expect(gap.stabilized(using: &filter).paired == gap.paired)
    }

    @Test func screenCoordinates() throws {
        let map = try profile()
        func mark(_ x: Double) -> IrisMark {
            let fit = IrisFit(x: x, y: 23.5, radius: 10, quality: 0.8)
            return IrisMark(IrisReading(state: .visible, fit: fit), geometry: nil, warp: nil)
        }
        func sample(_ left: IrisMark, faces: Int = 1, phase: BlinkPhase = .open) -> LiveGazeReading {
            let eyes = IrisFrame(right: mark(55.5), left: left, phase: phase)
            return LiveGazeReading(eyes: eyes, profile: map, faces: faces, index: 12, timestamp: 3)
        }
        let result = sample(mark(39.5))
        #expect(result.right.point == CGPoint(x: 0.75, y: 0.125))
        #expect(result.left.point == CGPoint(x: 0.25, y: 0.125))
        #expect(result.paired == CGPoint(x: 0.5, y: 0.125))
        #expect(result.current(at: 3.25))
        #expect(!result.current(at: 3.251))
        #expect(!result.current(at: 2.99))
        #expect(sample(mark(80)).state == "Off screen")
        let weak = sample(IrisMark(IrisReading(state: .weak), geometry: nil, warp: nil))
        #expect(weak.paired == nil && weak.right.point != nil)
        for invalid in [sample(mark(40), faces: 0), sample(mark(40), faces: 2), sample(mark(40), phase: .closed)] {
            #expect(invalid.paired == nil && invalid.right.point == nil && invalid.left.point == nil)
        }
    }

    private func plan(instrument: Bool = false, synthetic: Bool = false) throws -> LiveGazePlan {
        let plane = StoredPlane(
            width: 1280, height: 720, bytesPerRow: 1280, offset: 0, storedLength: 921600, rawLength: 921600)
        let first = StoredFrame(
            index: 0, presentationValue: 0, presentationTimescale: 30, hostSeconds: 0,
            pixelFormat: VirtualCamera.pixelFormat, planes: [plane], sha256: "", attachments: [:], effects: [:])
        let format = ActiveCameraFormat(
            index: 4, subtype: first.pixelFormat, minimumSeconds: 1 / 30, maximumSeconds: 1 / 30,
            backend: "AVFoundation")
        let context = RecordingContext(
            selector: "test", configuration: "test", hostClock: true,
            started: "2026-12-18", seconds: 1, synthetic: synthetic, activeFormat: format)
        let metadata = CameraMetadata(context, session: session, first: first, quality: RecordingQuality(), count: 1)
        let display = TargetSession(
            sessionID: session, displayName: "Test", widthPoints: 800, heightPoints: 500,
            topInsetPoints: 25, widthPixels: 1600, heightPixels: 1000, widthMillimeters: 300, heightMillimeters: 200,
            symbolPoints: 18, captureTimestampsOnHostClock: true)
        return try LiveGazePlan(profile: profile(instrument: instrument), metadata: metadata, display: display)
    }

    @Test func generatedFrames() async throws {
        #expect(throws: LocalFailure.self) { try plan(instrument: true) }
        #expect(throws: LocalFailure.self) { try plan(synthetic: true) }
        let setup = try plan()
        #expect(setup.mode.index == 4)
        let input = LiveGazeInput()
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 1)
        func send(_ i: Int64) throws {
            input.receive(
                try LocalBuffers.sample(
                    buffer, at: CMTime(value: i, timescale: 30), duration: VirtualCamera.frameDuration))
        }
        for index in 0...9 { try send(Int64(index)) }
        let latest = try #require(input.take())
        #expect(latest.index == 9 && latest.reset)
        #expect(input.take() == nil)
        var detector = LiveGazeDetector()
        let reading = try await detector.measure(latest, plan: setup)
        #expect(reading.faces == 0 && reading.paired == nil)
        try send(10)
        #expect(input.take()?.reset == false)
        input.drop()
        try send(11)
        #expect(input.take()?.reset == true)
        try send(15)
        #expect(input.take()?.reset == true)
        input.fail("Stopped")
        #expect(input.error == "Stopped")
    }

    @MainActor @Test func restart() async throws {
        let monitor = LiveGazeMonitor()
        let setup = try plan()
        let first = LiveGazeRun(plan: setup, publish: false)
        monitor.begin(first)
        await monitor.end()
        let second = LiveGazeRun(plan: setup, publish: true)
        monitor.begin(second)
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 2)
        let sample = try LocalBuffers.sample(buffer, at: .zero, duration: VirtualCamera.frameDuration)
        first.input.receive(sample)
        second.input.receive(sample)
        let deadline = ContinuousClock.now + .seconds(5)
        while monitor.processed == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(monitor.processed == 1)
        #expect(monitor.paired == 0)
        #expect(monitor.reading == nil)
        await monitor.end()
        #expect(monitor.run == nil)
    }
}
