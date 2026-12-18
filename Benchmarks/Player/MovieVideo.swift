import AVFoundation
import CoreImage
import CryptoKit

/// The player owns one decoder. Only a seek starts a new reader.
final class MovieVideo {
    private typealias Provider = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let transform: CGAffineTransform
    private var reader: AVAssetReader?
    private var provider: Provider?
    private var nextIndex: Int?
    let timeline: PlayerTimeline
    private let sampleTimes: [CMTime]

    nonisolated(nonsending) init(url: URL) async throws {
        let asset = AVURLAsset(
            url: url,
            options: [
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LocalFailure("No video track.")
        }
        self.asset = asset
        self.track = track
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        transform = try await flip.concatenating(track.load(.preferredTransform)).concatenating(flip)
        let csv = url.deletingLastPathComponent().appendingPathComponent("frames.csv")
        let labeled = FileManager.default.fileExists(atPath: csv.path)
        if labeled { try Self.verify(url) }
        let times = try await Self.index(asset, track: track)
        if labeled {
            timeline = try await PlayerTimeline.labeled(csv, scale: track.load(.naturalTimeScale))
            try timeline.checkSamples(times)
        } else {
            var video = try PlayerTimeline(times: times)
            video.movieEnd = try await track.load(.timeRange).end
            timeline = video
        }
        sampleTimes = times
    }

    private nonisolated(nonsending) static func index(_ asset: AVURLAsset, track: AVAssetTrack) async throws -> [CMTime]
    {
        let segments = try await track.load(.segments)
        let direct = segments.count == 1 && segments[0].timeMapping.source == segments[0].timeMapping.target
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let samples = reader.outputProvider(for: output)
        try reader.start()
        var times = [CMTime]()
        while let sample = try await samples.next() {
            try Task.checkCancellation()
            sample.withUnsafeSampleBuffer { packet in
                if packet.numSamples > 0 {
                    times.append(direct ? packet.presentationTimeStamp : packet.outputPresentationTimeStamp)
                }
            }
        }
        times.sort()
        guard zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw LocalFailure("Ambiguous movie timestamps.")
        }
        return times
    }

    private struct Entry: Decodable {
        let path: String
        let sha256: String
    }

    private static func verify(_ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let root = folder.deletingLastPathComponent().deletingLastPathComponent()
        let manifest = root.appendingPathComponent("manifest.json")
        try PlayerFiles.regular(manifest)
        try PlayerFiles.regular(folder.appendingPathComponent("frames.csv"))
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: manifest))
        guard let entry = entries.first(where: { root.appendingPathComponent($0.path).path == url.path })
        else { throw LocalFailure("No matching movie in the dataset manifest.") }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == entry.sha256
        else { throw LocalFailure("Movie checksum mismatch.") }
    }

    private func seek(_ time: CMTime) throws {
        reader?.cancelReading()
        nextIndex = nil
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        provider = reader.outputProvider(for: output)
        try reader.start()
        self.reader = reader
    }

    nonisolated(nonsending) func image(_ index: Int) async throws -> CIImage {
        let time = sampleTimes[index]
        if index != nextIndex { try seek(time) }
        nextIndex = nil
        while let sample = try await provider?.next() {
            try Task.checkCancellation()
            if sample.presentationTimeStamp < time { continue }
            guard sample.presentationTimeStamp == time else { break }
            let image = try sample.withUnsafeSampleBuffer { buffer in
                guard let pixel = buffer.imageBuffer else { throw LocalFailure("Missing video image.") }
                return CIImage(cvPixelBuffer: pixel).transformed(by: transform)
            }
            nextIndex = index + 1
            return image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
        }
        throw LocalFailure("No exact video sample for frame \(index) at \(time.seconds) s.")
    }
}

enum PlayerFiles {
    static func regular(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .volumeIsLocalKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.isUbiquitousItem != true,
            values.volumeIsLocal == true
        else { throw LocalFailure("Select a regular local file.") }
    }
}
