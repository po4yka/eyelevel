import AVFoundation
import CryptoKit

enum SoundSource: String, Codable, Sendable, CaseIterable {
    case system, microphone

    var title: String { self == .system ? "System audio" : "Microphone" }
    var flag: String { self == .system ? "--system-audio" : "--microphone" }
    var filename: String { "\(rawValue).f32" }

    static func selected(_ arguments: [String]) -> [Self] {
        allCases.filter { arguments.contains($0.flag) }
    }
}

struct RecordingAudio: Codable, Sendable {
    static let rate: Int32 = 48000
    static let stride = 8
    let source: SoundSource
    let start: Int64
    let frames: Int64
    let silence: Int64
    let trimmed: Int64
    let sha256: String

    static func budget(_ seconds: Double, count: Int) -> Int64 {
        Int64(seconds.rounded(.up)) * Int64(rate) * Int64(stride * count)
    }

    static func tick(_ time: CMTime) throws -> Int64 {
        let value = time.convertScale(rate, method: .default)
        guard time.isNumeric, value.isNumeric, value.value >= 0, value.value < Int64.max / 2 else {
            throw RecorderError.file("Invalid audio clock.")
        }
        return value.value
    }

    func open(_ directory: URL) throws -> FileHandle {
        let file = directory.appendingPathComponent(source.filename)
        try PlayerFiles.regular(file)
        let handle = try FileHandle(forReadingFrom: file)
        var hash = SHA256()
        guard frames > 0, frames <= 86401 * Int64(Self.rate), start >= 0, start < Int64.max / 2,
            (0..<frames).contains(silence), trimmed >= 0,
            try handle.seekToEnd() == UInt64(frames) * UInt64(Self.stride)
        else { throw RecorderError.file("Invalid \(source.title) length or timing.") }
        try handle.seek(toOffset: 0)
        while let bytes = try handle.read(upToCount: 1 << 20), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        guard Self.digest(hash) == sha256 else { throw RecorderError.file("\(source.title) checksum mismatch.") }
        try handle.seek(toOffset: 0)
        return handle
    }

    static func digest(_ hash: SHA256) -> String {
        hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func checkTiming(_ tracks: [Self], first: CMTime?, last: CMTime?) throws {
        guard let first, let last, !tracks.isEmpty, Set(tracks.map(\.source)).count == tracks.count else {
            throw RecorderError.file("Invalid audio source list.")
        }
        let begin = try tick(first)
        let end = try tick(last) + Int64(rate) / 30
        for track in tracks {
            let (stop, overflow) = track.start.addingReportingOverflow(track.frames)
            guard !overflow, track.start < end, stop > begin,
                track.start <= begin + Int64(rate), stop >= end - Int64(rate)
            else {
                throw RecorderError.incomplete("\(track.source.title) does not cover the camera interval.")
            }
        }
    }
}

/// Both inputs deliver 48 kHz float PCM. Copy the samples before returning the capture buffer.
struct SoundBlock: Sendable {
    let start: Int64
    let stereo: [Float]

    init(_ sample: CMSampleBuffer, hostTime: CMTime) throws {
        start = try RecordingAudio.tick(hostTime)
        let count = sample.numSamples
        guard sample.isValid, (1...48000).contains(count), let description = sample.formatDescription,
            let format = AVAudioFormat(formatDescription: description), format.commonFormat == .pcmFormatFloat32,
            format.sampleRate == Double(RecordingAudio.rate), (1...2).contains(format.channelCount),
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { throw RecorderError.incomplete("Expected mono or stereo 48 kHz float audio.") }
        pcm.frameLength = AVAudioFrameCount(count)
        try sample.copyPCMData(fromRange: 0..<count, into: pcm.mutableAudioBufferList)
        guard let channels = pcm.floatChannelData else { throw RecorderError.file("Missing PCM data.") }
        var values = [Float]()
        values.reserveCapacity(count * 2)
        for index in 0..<count {
            let left = channels[0][index * pcm.stride]
            let right = channels[Int(format.channelCount) - 1][index * pcm.stride]
            guard left.isFinite && right.isFinite else { throw RecorderError.file("Invalid audio sample.") }
            values.append(left)
            values.append(right)
        }
        stereo = values
    }
}

/// One serial storage queue owns this file. The host clock sets each block's position.
final class SoundWriter: @unchecked Sendable {
    let source: SoundSource
    let storage: RecordingStorage
    private let file: FileHandle
    private var closed = false
    private var hash = SHA256()
    private var first: Int64?
    private var frames: Int64 = 0
    private var silence: Int64 = 0
    private var trimmed: Int64 = 0

    init(_ source: SoundSource, directory: URL) throws {
        self.source = source
        storage = RecordingStorage(label: "eyelevel.audio.\(source.rawValue)", limit: 1 << 20, items: 256)
        file = try createRecordingFile(directory.appendingPathComponent(source.filename))
    }

    func enqueue(_ sample: CMSampleBuffer, clock: CMClock?, sink: RecordingSink, window: RecordingWindow) {
        let count = sample.numSamples
        guard (1...Int(RecordingAudio.rate)).contains(count) else {
            sink.store { throw RecorderError.incomplete("Invalid audio packet length.") }
            return
        }
        storage.submit(to: sink, bytes: count * RecordingAudio.stride) {
            guard let clock else { throw RecorderError.incomplete("Missing audio clock.") }
            let time = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
            let block = try SoundBlock(sample, hostTime: time)
            return { [self] in try append(block, window: window) }
        }
    }

    func append(_ block: SoundBlock, window: RecordingWindow) throws {
        let begin = max(block.start, Int64((window.start * 48000).rounded(.up)))
        let end = min(block.start + Int64(block.stereo.count / 2), Int64((window.deadline * 48000).rounded(.down)))
        guard begin < end else { return }
        let origin = first ?? begin
        first = origin
        let next = origin + frames
        guard end > next, begin - next <= Int64(RecordingAudio.rate) else {
            throw RecorderError.incomplete("\(source.title) clock reversed or stopped.")
        }
        if begin > next {
            let gap = begin - next
            try write(Data(count: Int(gap) * RecordingAudio.stride))
            silence += gap
        }
        let offset = max(begin, next)
        trimmed += offset - begin
        let range = Int(offset - block.start) * 2..<Int(end - block.start) * 2
        try block.stereo[range].withUnsafeBytes { try write(Data($0)) }
        frames = end - origin
    }

    private func write(_ bytes: Data) throws {
        try file.write(contentsOf: bytes)
        hash.update(data: bytes)
    }

    func abort() {
        guard !closed else { return }
        try? file.close()
        closed = true
    }

    func close() throws -> RecordingAudio {
        try closeRecordingFile(file)
        closed = true
        guard let first else { throw RecorderError.incomplete("No samples from \(source.title).") }
        return RecordingAudio(
            source: source, start: first, frames: frames, silence: silence, trimmed: trimmed,
            sha256: RecordingAudio.digest(hash))
    }
}
