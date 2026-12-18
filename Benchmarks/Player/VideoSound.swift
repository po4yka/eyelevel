import AVFoundation

struct SoundLevels: Equatable, Sendable {
    var system: Float = 0
    var microphone: Float = 0

    subscript(_ source: SoundSource) -> Float {
        source == .system ? system : microphone
    }

    var audible: Bool { system > 0 || microphone > 0 }
}

struct VideoSound: Sendable {
    private struct Input {
        let file: FileHandle
        let track: RecordingAudio
        let gain: Float

        func add(_ interval: Range<Int64>, to mix: inout [Float]) throws {
            let begin = max(interval.lowerBound, track.start)
            let end = min(interval.upperBound, track.start + track.frames)
            guard begin < end else { return }
            try file.seek(toOffset: UInt64((begin - track.start) * 8))
            let size = Int(end - begin) * RecordingAudio.stride
            guard let bytes = try file.read(upToCount: size), bytes.count == size else {
                throw LocalFailure("Incomplete audio track.")
            }
            let offset = Int(begin - interval.lowerBound) * 2
            bytes.withUnsafeBytes { raw in
                for i in 0..<(size / 4) {
                    let sample = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    mix[offset + i] += gain * sample
                }
            }
        }
    }

    private let inputs: [Input]
    private let start: Int64
    private let frameCount: Int64
    private let format: AVAudioFormat
    private var position: Int64 = 0

    init(timeline: PlayerTimeline, levels: SoundLevels, startTime: CMTime, endTime: CMTime) throws {
        guard let directory = timeline.audioDirectory, let tracks = timeline.metadata?.audio,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: true)
        else { throw LocalFailure("Missing recording audio.") }
        self.format = format
        start = try RecordingAudio.tick(startTime)
        frameCount = try RecordingAudio.tick(endTime) - start
        inputs = try SoundSource.allCases.compactMap { source in
            let gain = levels[source]
            guard gain != 0 else { return nil }
            guard (0...1).contains(gain), let track = tracks.first(where: { $0.source == source }) else {
                throw LocalFailure("Invalid \(source.title) selection.")
            }
            return Input(file: try track.open(directory), track: track, gain: gain)
        }
        guard frameCount > 0, !inputs.isEmpty else { throw LocalFailure("Empty audio interval.") }
    }

    mutating func next() throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let length = min(frameCount, position + 1024) - position
        guard length > 0 else { return nil }
        let first = start + position
        var mix = [Float](repeating: 0, count: Int(length) * 2)
        for input in inputs { try input.add(first..<(first + length), to: &mix) }
        for i in mix.indices { mix[i] = min(1, max(-1, mix[i])) }
        let sample = try Self.packet(mix, format: format, position: position)
        position += length
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }

    static func packet(_ samples: [Float], format: AVAudioFormat, position: Int64) throws -> sending CMSampleBuffer {
        let size = samples.count * MemoryLayout<Float>.size
        var data: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: size,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
                blockBufferOut: &data) == noErr, let data
        else { throw LocalFailure("Cannot allocate audio buffer.") }
        let status = samples.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: data, offsetIntoDestination: 0, dataLength: size)
        }
        var sample: CMSampleBuffer?
        let time = CMTime(value: position, timescale: RecordingAudio.rate)
        guard status == noErr,
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil,
                dataBuffer: data, formatDescription: format.formatDescription,
                sampleCount: samples.count / Int(format.channelCount), presentationTimeStamp: time,
                packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample
        else { throw LocalFailure("Cannot create the audio sample.") }
        return sample
    }
}
