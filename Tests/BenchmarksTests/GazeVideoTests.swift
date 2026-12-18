import AVFoundation
import CoreImage
import Testing

struct GazeVideoTests {
    private func source(_ folder: URL) async throws -> GazeVideo {
        let stream = folder.appendingPathComponent("camera", isDirectory: true)
        let writer = try FrameStreamWriter(directory: stream)
        let image = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(image, token: 9)
        let ticks = [0, 30, 70, 100, 135, 165, 190, 230]
        for tick in ticks {
            let time = CMTime(value: Int64(tick + 7000), timescale: 1000)
            try writer.append(image, time: time, hostSeconds: time.seconds, effects: [:])
        }
        try writer.close()
        let engine = PlayerEngine()
        var timeline = try await engine.open(stream)
        timeline.displayPixels = [1280, 720]
        let samples = ticks.enumerated().map { index, tick in
            let point = CGPoint(x: index < 3 ? 0.25 : 0.75, y: 0.25)
            return GazeTrace.Sample(
                time: Double(tick) / 1000, reset: index == 5, right: point,
                left: index == 6 ? nil : point)
        }
        let fixation = GazeEvent(
            kind: .fixation, start: 0, end: 0.07, first: 0, last: 2,
            origin: .zero, destination: .zero, center: .zero, spread: 0, peak: 0)
        let track = try PlayerGaze(
            input: .init(
                session: writer.sessionID.uuidString, day: "day",
                scenario: "grid", fit: "fit", samples: samples, events: [fixation]), display: [1280, 720],
            timeline: timeline)
        return try await GazeVideo(
            engine: engine, timeline: timeline, gaze: track,
            current: engine.frame(2, mode: .source), selection: 1...6)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let region = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { raw in
            let c = try #require(
                CGContext(
                    data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(region, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    @Test func layers() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let video = try await source(root)
        var options = GazeVideo.Options(path: false, fixations: false, cursor: false, clip: true)
        let heat = try await video.preview(options, index: 2)
        #expect(try pixel(heat, x: 320, y: 180)[0] > 120)
        #expect(try pixel(heat, x: 320, y: 540)[0] < 30)
        #expect(try pixel(heat, x: 960, y: 180)[0] < 30)
        #expect(video.snapshot(1, options: options)?.history.count == 1)
        #expect(video.snapshot(5, options: options)?.history.count == 1)
        #expect(video.snapshot(6, options: options)?.history.isEmpty == true)
        options.heat = false
        options.path = true
        let path = try await video.preview(options, index: 3)
        #expect(try pixel(path, x: 640, y: 180)[2] > 180)
        options.fixations = true
        let ring = try await video.preview(options, index: 2)
        #expect(try pixel(ring, x: 320, y: 164)[1] > 170)
        options.camera = true
        #expect(try await video.preview(options, index: 2).width == 2560)
    }

    @Test func roundTrip() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let video = try await source(root)
        let file = root.appendingPathComponent("clip.mp4")
        try await video.save(.init(clip: true), to: file) { _ in }
        let movie = PlayerEngine()
        let result = try await movie.open(file)
        #expect(result.times.count == 6)
        #expect(result.times.map { Int(($0.seconds * 1000).rounded()) } == [0, 40, 70, 105, 135, 160])
        let end = try #require(result.movieEnd)
        #expect(abs(end.seconds - 0.2) < 0.001)
        let output = try await movie.frame(1, mode: .source)
        #expect(output.source.width == 1280 && output.source.height == 720)
        let point = try pixel(output.source, x: 320, y: 180)
        #expect(point[0] > 170 && point[1] > 150 && point[2] < 120)
        let last = try await movie.frame(5, mode: .source)
        #expect(try pixel(last.source, x: 960, y: 180)[0] < 35)
        let asset = AVURLAsset(url: file)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test func movieAlignment() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let first = try await source(root)
        let file = root.appendingPathComponent("original.mp4")
        try await first.save(.init(), to: file) { _ in }
        let player = PlayerEngine()
        let timeline = try await player.open(file)
        let input = AreaStudy.Input(
            session: "selected", day: "day", scenario: "grid", fit: "fit",
            samples: try #require(first.gaze).samples, events: [])
        let track = try PlayerGaze(
            input: input, display: [1280, 720], timeline: timeline,
            screen: .init(session: input.session, offset: -0.05, aspect: 16.0 / 9))
        let movie = try await GazeVideo(
            engine: player, timeline: timeline, gaze: track,
            current: player.frame(3, mode: .source), selection: 3...5)
        let options = GazeVideo.Options(clip: true)
        #expect(movie.snapshot(0, options: .init()) == nil)
        #expect(movie.snapshot(3, options: options)?.time == 0.03)
        #expect(movie.snapshot(3, options: options)?.points.count == 1)
        let output = root.appendingPathComponent("aligned.mp4")
        try await movie.save(options, to: output) { _ in }
        let result = try await MovieVideo(url: output)
        #expect(result.timeline.times.map { Int(($0.seconds * 1000).rounded()) } == [0, 35, 65])
    }

    @Test func safeDestination() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let video = try await source(root)
        let file = root.appendingPathComponent("protected.mp4")
        try Data([7]).write(to: file)
        await #expect(throws: LocalFailure.self) { try await video.save(.init(), to: file) { _ in } }
        #expect(try Data(contentsOf: file) == Data([7]))
        let unsafe = root.deletingLastPathComponent().appendingPathComponent("external.mp4")
        await #expect(throws: RecorderError.self) { try await video.save(.init(), to: unsafe) { _ in } }
        let cancelled = root.appendingPathComponent("cancelled.mp4")
        let task = Task {
            try await video.save(.init(), to: cancelled) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["camera", "protected.mp4"])
    }
}
