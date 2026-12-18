import AVFoundation
import Foundation

struct GazeVideo: Identifiable, Sendable {
    let id = UUID()
    let engine: PlayerEngine
    let timeline: PlayerTimeline
    let gaze: PlayerGaze?
    let current: PlayerFrame
    let selection: ClosedRange<Int>

    struct Options: Equatable, Sendable {
        var eye = GazeTrace.Eye.binocular
        var path = true
        var fixations = true
        var heat = true
        var cursor = true
        var history = 2.0
        var opacity = 0.65
        var radius = 0.025
        var clip = false
        var camera = false
        var sound = SoundLevels()

        var visible: Bool { path || fixations || heat || cursor }
    }

    var hasDisplay: Bool { current.display != nil || gaze?.screen != nil }
    var aspect: Double {
        if let gaze { return gaze.aspect }
        let image = current.display ?? current.source
        return Double(image.width) / Double(image.height)
    }

    func ready(_ options: Options) -> Bool {
        if let gaze { return gaze.timelineID == timeline.id && options.visible }
        return timeline.metadata?.audio != nil && (hasDisplay || options.camera)
    }

    func range(_ options: Options) -> ClosedRange<Int> {
        options.clip ? selection : 0...(timeline.times.count - 1)
    }

    func end(_ range: ClosedRange<Int>) -> CMTime {
        let last = range.upperBound
        if last + 1 < timeline.times.count { return timeline.times[last + 1] }
        let time = timeline.times[last]
        if let end = timeline.movieEnd, end > time { return end }
        let interval = last > 0 ? time - timeline.times[last - 1] : .zero
        return time + (interval > .zero ? interval : VirtualCamera.frameDuration)
    }

    func snapshot(_ index: Int, options: Options) -> PlayerGaze.Snapshot? {
        let first = range(options).lowerBound
        return gaze?.snapshot(frame: index, eye: options.eye, seconds: options.history, firstFrame: first)
    }

    @concurrent func preview(_ options: Options, index: Int) async throws -> CGImage {
        let frame = try await source(index)
        try Task.checkCancellation()
        return try VideoDrawing(video: self, options: options).preview(frame)
    }

    private func source(_ index: Int) async throws -> PlayerFrame {
        if index == current.index { return current }
        return try await engine.exportFrame(index, timelineID: timeline.id)
    }

    @concurrent func save(_ options: Options, to url: URL, progress: @Sendable (Int) async -> Void) async throws {
        try Task.checkCancellation()
        let frames = range(options)
        guard ready(options), timeline.times.indices.contains(frames.lowerBound),
            timeline.times.indices.contains(frames.upperBound), url.isFileURL, url.pathExtension.lowercased() == "mp4"
        else { throw LocalFailure("Select a synchronized video, layers and an MP4 file.") }
        let folder = url.deletingLastPathComponent()
        guard try RecordingLimits.directory(folder.path).path == folder.path,
            !FileManager.default.fileExists(atPath: url.path)
        else { throw LocalFailure("Choose a new file in a local data folder without symbolic links.") }
        let temp = folder.appendingPathComponent(".eyelevel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temp, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("video.mp4")
        let drawing = VideoDrawing(video: self, options: options)
        try await write(drawing, file: file, frames: frames, progress: progress)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Task.checkCancellation()
        guard renamex_np(file.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func write(
        _ drawing: VideoDrawing, file: URL, frames: ClosedRange<Int>,
        progress: @Sendable (Int) async -> Void
    ) async throws {
        let start = timeline.times[frames.lowerBound]
        let levels = drawing.options.sound
        let sound =
            levels.audible
            ? try VideoSound(
                timeline: timeline, levels: levels,
                startTime: start, endTime: end(frames)) : nil
        let output = try VideoEncoder(file: file, size: drawing.size, audio: sound != nil)
        defer { output.cancelIfActive() }
        // Each writer input has independent backpressure. Always finish both on early exit.
        async let audio: Void = output.writeAudio(sound)
        let stop = try await writePictures(drawing, frames: frames, output: output, progress: progress)
        try await audio
        try Task.checkCancellation()
        try await output.finish(at: stop)
    }

    private func writePictures(
        _ drawing: VideoDrawing, frames: ClosedRange<Int>, output: VideoEncoder,
        progress: @Sendable (Int) async -> Void
    ) async throws -> CMTime {
        defer { output.finishPictures() }
        let start = timeline.times[frames.lowerBound]
        var previous = CMTime.negativeInfinity
        for index in frames {
            try Task.checkCancellation()
            let time = (timeline.times[index] - start).convertScale(VideoEncoder.scale, method: .default)
            guard time > previous else { throw LocalFailure("Video frame times must increase.") }
            previous = time
            let frame = try await source(index)
            let pixels = try autoreleasepool { try drawing.render(frame, pool: output.pool) }
            try await output.append(pixels, time: time)
            let count = index - frames.lowerBound + 1
            if count.isMultiple(of: 5) || count == frames.count { await progress(count) }
        }
        try Task.checkCancellation()
        let stop = (end(frames) - start).convertScale(VideoEncoder.scale, method: .default)
        guard stop > previous else { throw LocalFailure("The last frame has no duration.") }
        return stop
    }
}

private final class VideoEncoder: @unchecked Sendable {
    static let scale: CMTimeScale = 60000
    let pool: CVMutablePixelBuffer.Pool
    private let writer: AVAssetWriter
    private let receiver: AVAssetWriterInput.PixelBufferReceiver

    private let audioReceiver: AVAssetWriterInput.SampleBufferReceiver?

    init(file: URL, size: CGSize, audio: Bool) throws {
        writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
            ])
        input.mediaTimeScale = Self.scale
        writer.movieTimeScale = input.mediaTimeScale
        guard writer.canAdd(input) else { throw LocalFailure("H.264 encoding is unavailable.") }
        let pixels = CVPixelBufferCreationAttributes(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
            size: .init(width: Int(size.width), height: Int(size.height)))
        receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: pixels)
        if audio {
            let sound = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000,
                ])
            guard writer.canAdd(sound) else { throw LocalFailure("AAC encoding is unavailable.") }
            audioReceiver = writer.inputReceiver(for: sound)
        } else {
            audioReceiver = nil
        }
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        guard let pool = receiver.pixelBufferPool else {
            writer.cancelWriting()
            throw LocalFailure("The encoder has no video buffer pool.")
        }
        self.pool = pool
    }

    func append(_ pixels: CVReadOnlyPixelBuffer, time: CMTime) async throws {
        try await receiver.append(pixels, with: time)
    }

    func finishPictures() { receiver.finish() }

    @concurrent func writeAudio(_ source: VideoSound?) async throws {
        guard let audioReceiver, var sound = source else { return }
        defer { audioReceiver.finish() }
        while let sample = try sound.next() {
            try Task.checkCancellation()
            try await audioReceiver.append(sample)
        }
    }

    func finish(at end: CMTime) async throws {
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LocalFailure("Cannot finish the MP4.") }
    }

    func cancelIfActive() {
        if writer.status == .writing { writer.cancelWriting() }
    }
}
