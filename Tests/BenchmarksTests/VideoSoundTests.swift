import AVFoundation
import Testing

struct VideoSoundTests {
    private func block(_ samples: [Float], at start: Int64, channels: UInt32 = 1) throws -> SoundBlock {
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: channels, interleaved: true))
        let raw = try VideoSound.packet(samples, format: format, position: start)
        return try SoundBlock(raw, hostTime: raw.presentationTimeStamp)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func sharedStopBoundary() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let camera = RecordingWindow(start: 10, seconds: 30)
        let screen = camera
        let microphone = camera
        let crossing = try block([1, 2, 3, 4], at: 527998)
        let late = try block([5, 6], at: 528000)
        camera.stop(at: 11)
        screen.stop(at: 12)
        #expect(!screen.contains(11))
        #expect(!microphone.contains(11.1))
        #expect(camera.contains(10.99))
        for source in SoundSource.allCases {
            let writer = try SoundWriter(source, directory: dir)
            try writer.append(crossing, window: microphone)
            try writer.append(late, window: microphone)
            let track = try writer.close()
            #expect(track.start == 527998 && track.frames == 2)
            let expected: [Float] = [1, 1, 2, 2]
            let bytes = try track.open(dir).readToEnd()
            #expect(bytes == expected.withUnsafeBytes { Data($0) })
        }
    }

    @Test func packetTiming() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let writer = try SoundWriter(.microphone, directory: dir)
        let window = RecordingWindow(start: 1, seconds: 3)
        try writer.append(block([0, 1, 2], at: 47999), window: window)
        try writer.append(block([3, 4], at: 48004), window: window)
        try writer.append(block([4, 5], at: 48005), window: window)
        #expect(throws: RecorderError.self) { try writer.append(block([3], at: 48004), window: window) }
        #expect(throws: RecorderError.self) { try writer.append(block([3], at: 98004), window: window) }
        #expect(throws: RecorderError.self) { try block([.nan], at: 0) }
        let track = try writer.close()
        #expect(track.start == 48000 && track.frames == 7)
        #expect(track.silence == 2 && track.trimmed == 1)
        let expected: [Float] = [1, 1, 2, 2, 0, 0, 0, 0, 3, 3, 4, 4, 5, 5]
        let bytes = try track.open(dir).readToEnd()
        #expect(bytes == expected.withUnsafeBytes { Data($0) })
        try Data(count: 56).write(to: dir.appendingPathComponent(track.source.filename))
        #expect(throws: RecorderError.self) { try track.open(dir) }
        #expect(throws: RecorderError.self) { try SoundWriter(.system, directory: dir).close() }
    }

    private func source(_ dir: URL) async throws -> GazeVideo {
        let stream = dir.appendingPathComponent("camera", isDirectory: true)
        let writer = try FrameStreamWriter(directory: stream)
        let image = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(image, token: 7)
        for i in 0..<30 {
            let t = CMTime(value: Int64(300 + i), timescale: 30)
            try writer.append(image, time: t, hostSeconds: t.seconds, effects: [:])
        }
        let window = RecordingWindow(start: 10, seconds: 1)
        let system = try SoundWriter(.system, directory: stream)
        let mic = try SoundWriter(.microphone, directory: stream)
        let tone = (0..<48000).map { Float(0.5 * sin(Double($0) * .pi / 60)) }
        try system.append(block(tone.flatMap { [$0, 0] }, at: 480000, channels: 2), window: window)
        try mic.append(block(tone, at: 499200), window: window)
        var context = RecordingContext(
            selector: "test", configuration: "hd", hostClock: true, started: "test", seconds: 1, synthetic: true)
        context.audio = try [system.close(), mic.close()]
        try writer.close(context: context)
        let engine = PlayerEngine()
        let timeline = try await engine.open(stream)
        return try await GazeVideo(
            engine: engine, timeline: timeline, gaze: nil, current: engine.frame(0, mode: .source), selection: 6...23)
    }

    @Test func isolateSource() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let video = try await source(dir)
        let start = video.timeline.times[15]
        var sound = try VideoSound(
            timeline: video.timeline, levels: .init(microphone: 0.5),
            startTime: start, endTime: start + CMTime(value: 1, timescale: 100))
        let packet = try #require(try sound.next())
        let samples = try packet.withUnsafeSampleBuffer { try SoundBlock($0, hostTime: .zero).stereo }
        #expect(samples.count == 960)
        #expect(samples[60] == 0.25 && samples[61] == 0.25)
        #expect(try sound.next() == nil)
    }

    @Test func synchronizedClip() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let video = try await source(dir)
        #expect(!video.ready(.init()))
        let file = dir.appendingPathComponent("sound.mp4")
        let options = GazeVideo.Options(clip: true, camera: true, sound: .init(system: 0.5, microphone: 0.5))
        try await video.save(options, to: file) { _ in }
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first)
        let duration = try await track.load(.timeRange).duration.seconds
        #expect(abs(duration - 0.6) < 0.025)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
            ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var samples = [Float]()
        while let sample = try await provider.next() {
            try sample.withUnsafeSampleBuffer { raw in
                samples += try SoundBlock(raw, hostTime: .zero).stereo
            }
        }
        try #require(samples.count > 48000)
        #expect(abs(samples[3000]) + abs(samples[3030]) > 0.15)
        let onset = try #require(stride(from: 1, to: samples.count, by: 2).first { abs(samples[$0]) > 0.1 })
        #expect(abs(Double(onset) / 96000 - 0.2) < 0.03)
    }
}
