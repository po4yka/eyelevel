import AVFoundation
import Testing

struct RecordingStorageTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let window = RecordingWindow(start: 0, seconds: 30)

    @Test func captureDelegateBeforeStartup() {
        let camera = CameraCapture(onFrame: { _, _ in })
        let output = camera.videoOutput()
        #expect(output.sampleBufferDelegate === camera)
        #expect(output.sampleBufferCallbackQueue != nil)
    }

    @Test func audioDuringVideoStall() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try RecordingSink(directory: folder, window: window)
        let release = DispatchSemaphore(value: 0)
        sink.submit { { #expect(release.wait(timeout: .now() + 10) == .success) } }
        defer { release.signal() }
        let image = try LocalBuffers(size: .fullHD).take()
        try SyntheticSource.paint(image, token: 9)
        for index in 0..<8 {
            let time = CMTime(value: Int64(index), timescale: 30)
            sink.enqueue(image, time: time, arrival: time.seconds, effects: [:])
        }
        let writers = try SoundSource.allCases.map { try SoundWriter($0, directory: folder) }
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: true))
        for index in 0..<64 {
            let packet = try VideoSound.packet(
                [Float](repeating: 0.25, count: 480), format: format, position: Int64(index * 480))
            for writer in writers {
                writer.enqueue(packet, clock: CMClockGetHostTimeClock(), sink: sink, window: window)
            }
        }
        for writer in writers {
            writer.storage.drain()
            let track = try writer.close()
            #expect(track.frames == 64 * 480 && track.silence == 0 && track.trimmed == 0)
            #expect(writer.storage.peak <= 64 * 480 * RecordingAudio.stride)
            try track.open(folder).close()
        }
        #expect(sink.error == nil)
        #expect(sink.peakReservation == RecordingSink.minimumCharge + 8 * 1920 * 1080 * 3 / 2)
        release.signal()
        let end = try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        #expect(end.frames == 8 && end.dropped == 0)
        #expect(try FrameStreamReader(directory: folder).verify().usable)
    }

    @Test(arguments: [true, false])
    func audioLimitsBeforeCopy(bytes: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try RecordingSink(directory: folder, window: window)
        let writer = try SoundWriter(.system, directory: folder)
        let storage = writer.storage
        let release = DispatchSemaphore(value: 0)
        let count = bytes ? 4 : 256
        let charge = bytes ? 262144 : RecordingAudio.stride
        storage.submit(to: sink, bytes: charge) { { #expect(release.wait(timeout: .now() + 10) == .success) } }
        for _ in 1..<count { storage.submit(to: sink, bytes: charge) { {} } }
        #expect(sink.error == nil)
        #expect(storage.peak == count * charge)
        storage.submit(to: sink, bytes: RecordingAudio.stride) {
            Issue.record("Exceeded the audio queue limit before copying a block.")
            return {}
        }
        release.signal()
        storage.drain()
        #expect(storage.fraction == 0)
        #expect(sink.failure(.running)?.contains("queue full") == true)
        writer.abort()
        #expect(throws: RecorderError.self) {
            try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
    }

    @Test func failedAudioPreparationReleasesReservation() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try RecordingSink(directory: folder, window: window)
        let writer = try SoundWriter(.microphone, directory: folder)
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: true))
        let packet = try VideoSound.packet([1, 2], format: format, position: 0)
        writer.enqueue(packet, clock: nil, sink: sink, window: window)
        #expect(sink.failure(.running)?.contains("Missing audio clock") == true)
        #expect(writer.storage.peak == 2 * RecordingAudio.stride)
        #expect(writer.storage.fraction == 0)
        writer.abort()
        writer.abort()
    }

    @Test func pairedCameraStart() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try RecordingSink(directory: folder, window: window)
        let image = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(image, token: 11)
        sink.pairWithDisplay(at: CMTime(value: 3, timescale: 1))
        sink.enqueueDrop(time: CMTime(value: 88, timescale: 30), reason: "before screen")
        for index in 89...91 {
            let time = CMTime(value: Int64(index), timescale: 30)
            sink.enqueue(image, time: time, arrival: time.seconds + 0.075, effects: [:])
        }
        let end = try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        #expect(sink.preRollFrames == 1 && sink.preRollDrops == 1)
        #expect(end.frames == 2 && end.dropped == 0)
        var times = [CMTime]()
        let result = try FrameStreamReader(directory: folder).verify { entry, _ in
            if let frame = entry.frame { times.append(frame.pts) }
        }
        #expect(result.usable)
        #expect(times == [CMTime(value: 90, timescale: 30), CMTime(value: 91, timescale: 30)])
    }

    @Test func pairedStartRetainsDropsAndClockFailures() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sink = try RecordingSink(directory: folder, window: window)
        let image = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(image, token: 11)
        let first = CMTime(value: 3, timescale: 1)
        sink.pairWithDisplay(at: first)
        sink.enqueueDrop(time: first, reason: "late")
        sink.enqueue(image, time: CMTime(value: 89, timescale: 30), arrival: 4, effects: [:])
        let end = try sink.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        #expect(end.dropped == 1 && end.frames == 1)
        #expect(sink.preRollFrames == 0 && sink.preRollDrops == 0)
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: folder).verify() }
    }
}
