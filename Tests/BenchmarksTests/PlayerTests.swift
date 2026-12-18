import CoreGraphics
import CoreMedia
import Foundation
import Testing

struct PlayerTests {
    @Test func variableTimeAndLoop() throws {
        let times = [720, 740, 793, 815].map { CMTime(value: $0, timescale: 600) }
        let timeline = try PlayerTimeline(times: times)
        #expect(timeline.elapsed(0) == 0)
        #expect(timeline.elapsed(2) == 73.0 / 600)
        #expect(timeline.next(after: 3, loop: nil) == nil)
        #expect(timeline.next(after: 0, loop: 1...2) == 1)
        #expect(timeline.next(after: 1, loop: 1...2) == 2)
        #expect(timeline.next(after: 2, loop: 1...2) == 1)
        #expect(timeline.next(after: 3, loop: 3...3) == 3)
        #expect(throws: LocalFailure.self) { try PlayerTimeline(times: []) }
        #expect(throws: LocalFailure.self) { try PlayerTimeline(times: times.reversed()) }
        #expect(throws: LocalFailure.self) { try PlayerTimeline(times: [.invalid]) }
    }

    @Test func removedEditGap() throws {
        let times = [720, 740, 800, 820].map { CMTime(value: $0, timescale: 600) }
        let samples = [0, 20, 40, 60].map { CMTime(value: $0, timescale: 600) }
        let timeline = try PlayerTimeline(times: times, gaps: [2])
        try timeline.checkSamples(samples)
        #expect(throws: LocalFailure.self) { try timeline.checkSamples(Array(samples.dropLast())) }
        #expect(throws: LocalFailure.self) { try PlayerTimeline(times: times).checkSamples(samples) }
        #expect(throws: LocalFailure.self) { try timeline.checkSamples([.zero, .zero, samples[2], samples[3]]) }
    }

    @Test func blinkAndGap() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let fields =
            "frame,pts,time_s,gap_before,blink_id,horizontal,vertical,right_valid,left_valid,right_iris_reliable,left_iris_reliable"
        let rows = [
            fields, "0,0,0,False,0,near,down,False,False,False,False",
            "1,1,0.1,False,1,unknown,unknown,False,False,False,False",
            "2,2,0.2,False,1,unknown,unknown,False,False,False,False",
            "3,5,0.5,True,2,unknown,unknown,False,False,False,False",
        ]
        let text = rows.joined(separator: "\r\n") + "\r\n"
        try Data(text.utf8).write(to: file)
        let timeline = try PlayerTimeline.labeled(file, scale: 10)
        #expect(timeline.blinks == [1, 3])
        #expect(timeline.gaps == [3])
        #expect(timeline.labels[0].direction == "near / down")
        #expect(throws: LocalFailure.self) { try PlayerTimeline.labeled(file, scale: 20) }
        try Data(text.replacingOccurrences(of: "2,2,0.2", with: "2,1,0.1").utf8).write(to: file)
        #expect(throws: LocalFailure.self) { try PlayerTimeline.labeled(file, scale: 10) }
    }

    @Test func reliableIrisOnly() throws {
        var row = [
            "gap_before": "False", "blink_id": "0", "horizontal": "near", "vertical": "up",
            "left_valid": "False", "left_iris_reliable": "False", "right_valid": "True", "right_x0": "20",
            "right_y0": "12", "right_x1": "54", "right_y1": "40",
            "right_iris_x": "40", "right_iris_y": "24", "right_iris_diameter_px": "16", "right_iris_reliable": "True",
        ]
        let label = try PlayerLabel(row: row)
        #expect(label.eyes.first?.center == CGPoint(x: 40, y: 24))
        #expect(label.eyes.first?.radius == 8)
        row["right_iris_reliable"] = "False"
        #expect(try PlayerLabel(row: row).eyes.first?.center == nil)
        row["right_x1"] = "10"
        #expect(throws: LocalFailure.self) { try PlayerLabel(row: row) }
    }

    @Test func seekAndVerify() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let group = data.appendingPathComponent("rig")
        try SyntheticRig.write(to: group)
        let stream = group.appendingPathComponent("a", isDirectory: true)
        let engine = PlayerEngine()
        let timeline = try await engine.open(stream)
        #expect(timeline.times.count == 16)
        for index in [0, 3, 15, 2, 0] {
            let frame = try await engine.frame(index, mode: .source)
            #expect(frame.index == index)
            #expect(try bright(frame.source) == (index == 2 || index == 3))
        }
        await #expect(throws: LocalFailure.self) { try await engine.frame(16, mode: .source) }
        let file = try FileHandle(forWritingTo: stream.appendingPathComponent(FrameStreamWriter.framesFile))
        try file.truncate(atOffset: 0)
        try file.close()
        await #expect(throws: RecorderError.self) { try await engine.frame(0, mode: .source) }
        await #expect(throws: RecorderError.self) { try await engine.open(stream) }
    }

    @MainActor
    @Test func playbackCommands() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let group = data.appendingPathComponent("rig")
        try SyntheticRig.write(to: group)
        let model = PlayerModel()
        defer { model.close() }
        model.open(group.appendingPathComponent("a", isDirectory: true))
        try await waitForFrame(model, at: 0)
        try await checkScan(model)
        try await pauseWithPin(model)
        model.seek(2)
        model.seek(4)
        model.seek(14)
        try await waitForFrame(model, at: 14)
        model.toggle()
        try await waitForFrame(model, at: 15)
        #expect(!model.playing)
        model.repeatRange(3..<4)
        #expect(model.loop && model.lower == 3 && model.upper == 3)
        try await waitForFrame(model, at: 3)
        #expect(model.reference?.index == 0)
        model.toggle()
        try await waitForFrame(model, at: 3)
        #expect(model.playing)
        model.toggle()
        #expect(!model.playing)
        model.open(group.appendingPathComponent("missing", isDirectory: true))
        model.open(group.appendingPathComponent("b", isDirectory: true))
        try await waitForFrame(model, at: 0)
        #expect(!model.loop)
        #expect(model.reference == nil && model.marks.isEmpty && model.quality == nil)
        #expect(model.timeline?.times.first == CMTime(value: 60, timescale: 60000))
    }

    @MainActor
    private func checkScan(_ model: PlayerModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        model.scanQuality()
        while model.quality == nil {
            if let message = model.error { throw LocalFailure(message) }
            guard ContinuousClock.now < deadline else { throw LocalFailure("Quality scan timeout.") }
            try await Task.sleep(for: .milliseconds(5))
        }
        let scan = try #require(model.quality)
        #expect(scan.samples.count == 16)
        #expect(scan.unreliable == 16)
        #expect(scan.losses.first == 0)
        model.scanQuality()
        while model.scanProgress == nil {
            guard ContinuousClock.now < deadline else { throw LocalFailure("Rescan did not start.") }
            try await Task.sleep(for: .milliseconds(1))
        }
        model.cancelScan()
        model.seek(0)
        try await waitForFrame(model, at: 0)
        #expect(model.scanProgress == nil && model.quality?.samples.count == 16)
    }

    @MainActor
    private func pauseWithPin(_ model: PlayerModel) async throws {
        let displayed = try #require(model.frame?.source)
        model.mark()
        model.pin()
        #expect(model.marks == [0])
        #expect(model.reference?.source === displayed)
        #expect(model.frame?.entry?.index == 0)
        model.speed = 0.1
        model.toggle()
        try await Task.sleep(for: .milliseconds(30))
        model.toggle()
        #expect(model.frame?.source === displayed)
        model.speed = 1
    }

    @MainActor
    private func waitForFrame(_ model: PlayerModel, at index: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.frame?.index != index {
            if let message = model.error { throw LocalFailure(message) }
            guard ContinuousClock.now < deadline else { throw LocalFailure("Player timeout.") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func bright(_ image: CGImage) throws -> Bool {
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data)
        return bytes.load(as: UInt8.self) > 150
    }

    @Test func causalGapsAndChart() throws {
        let prefix = [0, 1, 2, 4, 5].map { CMTime(value: $0, timescale: 30) }
        let suffix = (1...100).map { CMTime(value: 5 + Int64($0) * 2, timescale: 30) }
        #expect(try PlayerTimeline(times: prefix).gaps == [3])
        #expect(try PlayerTimeline(times: prefix + suffix).gaps.filter { $0 < 5 } == [3])
        let fast = try PlayerTimeline(times: (0...600).map { CMTime(value: Int64($0), timescale: 120) })
        #expect(fast.chartWindow(at: 300) == 60...540)
        #expect(fast.chartWindow(at: 0) == 0...240)
    }

}
