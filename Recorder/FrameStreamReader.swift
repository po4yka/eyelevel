import Compression
import CryptoKit
import Foundation

/// Read one bounded record at a time. A damaged file without line breaks cannot grow the buffer without a limit.
enum RecordingLines {
    static let limit = 1_048_576

    static func read(_ url: URL, visit: (Data) throws -> Void) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var line = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            var tail = chunk[...]
            while let newline = tail.firstIndex(of: 10) {
                line.append(tail[..<newline])
                guard !line.isEmpty, line.count <= limit else { throw RecorderError.file("invalid line length") }
                try autoreleasepool { try visit(line) }
                line.removeAll(keepingCapacity: true)
                tail = tail[(newline + 1)...]
            }
            line.append(tail)
            guard line.count <= limit else { throw RecorderError.file("line too long") }
        }
        guard line.isEmpty else { throw RecorderError.file("incomplete last line") }
    }
}

/// Validates the index and reads one frame at a time.
struct FrameStreamReader {
    struct Report {
        var metadata: CameraMetadata?
        var targets: TargetLog.Contents?
        var events: [TargetEvent]? { targets?.events }
        var frames = 0
        var dropped = 0
        var quality = RecordingQuality()
        var failed = 0
        var examples: [Int] = []

        func validate(_ end: StreamEnd, size: UInt64, offset: UInt64, indexHash: SHA256) throws {
            guard frames == end.frames, dropped == end.dropped, size == offset, end.bytes == size,
                end.indexSHA256
                    == StreamEnd.checksum(indexHash, sessionID: end.sessionID, targetsSHA256: end.targetsSHA256)
            else { throw RecorderError.file("index, end record and data do not agree") }
        }
    }

    let directory: URL

    private func metadata(_ end: StreamEnd, first: StoredFrame?, hash: inout SHA256) throws -> CameraMetadata? {
        let url = directory.appendingPathComponent(CameraMetadata.file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let raw = try CameraMetadata.readFile(url)
        hash.update(data: raw)
        let value = try JSONDecoder().decode(CameraMetadata.self, from: raw)
        try value.validate(session: end.sessionID, first: first, targets: end.targetsSHA256 != StreamEnd.noTargets)
        return value
    }

    func verify(visit: (StreamEntry, [Data]) throws -> Void = { _, _ in }) throws -> Report {
        try verifyCamera(screen: { _ in }, visit: visit)
    }

    func verifyCamera(screen: (StoredFrame) throws -> Void, visit: (StreamEntry, [Data]) throws -> Void) throws
        -> Report
    {
        var first: StoredFrame?
        var last: StoredFrame?
        let report = try verifyRaw { entry, planes in
            if first == nil { first = entry.frame }
            if let frame = entry.frame { last = frame }
            try visit(entry, planes)
        }
        if let tracks = report.metadata?.audio {
            try RecordingAudio.checkTiming(tracks, first: first?.pts, last: last?.pts)
            for track in tracks { try track.open(directory).close() }
        }
        if let camera = report.metadata, let link = camera.screen {
            let display = report.targets.map { [$0.session.widthPixels, $0.session.heightPixels] }
            try link.verify(in: directory, camera: camera, first: first, display: display, visit: screen)
        }
        return report
    }

    func verifyRaw(visit: (StreamEntry, [Data]) throws -> Void) throws -> Report {
        let data = try FileHandle(forReadingFrom: directory.appendingPathComponent(FrameStreamWriter.framesFile))
        defer { try? data.close() }
        let size = try data.seekToEnd()

        var indexHash = SHA256()
        var report = Report()
        var offset: UInt64 = 0
        var first: StoredFrame?
        var ended = false
        var timeline = RecordingTimeline()
        try RecordingLines.read(directory.appendingPathComponent(FrameStreamWriter.indexFile)) { bytes in
            let entry = try JSONDecoder().decode(StreamEntry.self, from: bytes)
            guard !ended else { throw RecorderError.file("record after end") }
            switch (entry.frame, entry.dropped, entry.end) {
            case (let frame?, nil, nil):
                guard frame.index == report.frames
                else { throw RecorderError.file("invalid frame index or time") }
                try timeline.append(
                    value: frame.presentationValue, scale: frame.presentationTimescale, arrival: frame.hostSeconds)
                if first == nil { first = frame }
                try Self.validate(frame, offset: &offset, size: size)
                try Self.check(frame, entry: entry, data: data, report: &report, visit: visit)
            case (nil, let drop?, nil):
                try timeline.append(value: drop.presentationValue, scale: drop.presentationTimescale)
                guard !drop.reason.isEmpty else { throw RecorderError.file("invalid drop") }
                report.dropped += 1
                try visit(entry, [])
            case (nil, nil, let end?):
                report.metadata = try metadata(end, first: first, hash: &indexHash)
                try report.validate(end, size: size, offset: offset, indexHash: indexHash)
                report.targets = try timeline.verifyTargets(in: directory, end: end, metadata: report.metadata)
                ended = true
                try visit(entry, [])
                return
            default: throw RecorderError.file("expected one record per line")
            }
            indexHash.update(data: bytes)
            indexHash.update(data: Data([10]))
        }
        guard ended else { throw RecorderError.file("missing end record") }
        return report
    }

    private static func validate(_ frame: StoredFrame, offset: inout UInt64, size: UInt64) throws {
        let sample = try PlaneRows.sampleBytes(frame.pixelFormat)
        guard frame.planes.count == 2, let y = frame.planes.first,
            (1...8192).contains(y.width), (1...8192).contains(y.height)
        else { throw RecorderError.file("invalid frame dimensions") }
        for (index, plane) in frame.planes.enumerated() {
            let width = index == 0 ? y.width : (y.width + 1) / 2
            let height = index == 0 ? y.height : (y.height + 1) / 2
            let row = width * sample * (index == 0 ? 1 : 2)
            guard plane.width == width, plane.height == height, plane.bytesPerRow == row,
                plane.rawLength == row * height, (1...plane.rawLength).contains(plane.storedLength),
                plane.offset == offset, UInt64(plane.storedLength) <= size - offset
            else { throw RecorderError.file("invalid plane in frame \(frame.index)") }
            offset += UInt64(plane.storedLength)
        }
    }

    private static func check(
        _ frame: StoredFrame, entry: StreamEntry, data: FileHandle, report: inout Report,
        visit: (StreamEntry, [Data]) throws -> Void
    ) throws {
        report.quality.observe(frame)
        report.frames += 1
        let planes: [Data]
        do {
            planes = try verifiedPlanes(frame, from: data)
        } catch {
            report.failed += 1
            if report.examples.count < 10 { report.examples.append(frame.index) }
            return
        }
        try visit(entry, planes)
    }

    /// Recheck the bytes of an indexed frame after a seek.
    static func verifiedPlanes(_ frame: StoredFrame, from data: FileHandle) throws -> [Data] {
        let planes = try frame.planes.map { try read($0, from: data) }
        var hash = SHA256()
        for plane in planes { hash.update(data: plane) }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == frame.sha256 else {
            throw RecorderError.file("frame checksum")
        }
        return planes
    }

    private static func read(_ plane: StoredPlane, from data: FileHandle) throws -> Data {
        try data.seek(toOffset: plane.offset)
        guard let stored = try data.read(upToCount: plane.storedLength), stored.count == plane.storedLength else {
            throw RecorderError.file("short plane")
        }
        if plane.storedLength == plane.rawLength { return stored }
        // One extra byte distinguishes a longer decoded plane from an exact fit.
        var raw = Data(count: plane.rawLength + 1)
        let count = raw.withUnsafeMutableBytes { target in
            stored.withUnsafeBytes { source in
                guard let dst = target.bindMemory(to: UInt8.self).baseAddress,
                    let src = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(dst, target.count, src, source.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard count == plane.rawLength else { throw RecorderError.file("invalid plane length") }
        raw.removeLast()
        return raw
    }
}
