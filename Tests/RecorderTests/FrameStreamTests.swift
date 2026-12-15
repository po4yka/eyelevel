import CoreMedia
import CoreVideo
import Foundation
import Testing

@Suite("Recorder frame stream")
struct FrameStreamTests {
    /// A size that gives the planes row padding.
    static let (width, height) = (1270, 718)

    @Test("Each stored plane is equal to the rows of the capture buffer, and the bit-exact test finds a changed byte")
    func bitExact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Noise does not compress, a constant compresses, and the 10-bit format has two bytes for each sample.
        let buffers = [
            try Self.makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { _ in UInt8.random(in: 0...255) },
            try Self.makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) { _ in 128 },
            try Self.makeBuffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { UInt8($0 % 251) },
        ]
        let writer = try FrameStreamWriter(directory: directory)
        for (index, buffer) in buffers.enumerated() {
            let time = CMTime(value: CMTimeValue(index) * 1001, timescale: 30000)
            try writer.append(buffer, time: time, hostSeconds: Double(index), effects: ["portrait": index == 1])
            if index == 0 { try writer.appendDrop(time: time, reason: "late") }
        }
        try writer.close()
        #expect(writer.frames == 3 && writer.dropped == 1 && writer.storedBytes < writer.rawBytes)

        var entries: [StreamEntry] = []
        var decoded: [[Data]] = []
        let report = try FrameStreamReader(directory: directory).verify { entry, planes in
            entries.append(entry)
            if entry.frame != nil { decoded.append(planes) }
        }
        let frames = entries.compactMap(\.frame)
        #expect(entries.count == 5 && entries[1].dropped?.reason == "late")
        #expect(report.frames == 3 && report.dropped == 1)
        for (frame, buffer) in zip(frames, buffers) {
            // 1270 samples in each row of each plane: luma, and 635 pairs of chroma. The 10-bit format has two bytes for each.
            let rowBytes = frame.index == 2 ? 2540 : 1270
            #expect(frame.planes.map(\.rawLength) == [rowBytes * 718, rowBytes * 359])
            #expect(try decoded[frame.index] == Self.rows(of: buffer, rowBytes: rowBytes))
            #expect(frame.pixelFormat == CVPixelBufferGetPixelFormatType(buffer))
            #expect(frame.planes.map(\.bytesPerRow) == [rowBytes, rowBytes])
            #expect(frame.presentationTimescale == 30000 && frame.hostSeconds == Double(frame.index))
        }
        #expect(frames[1].presentationValue == 1001 && frames[1].effects == ["portrait": true])
        #expect(frames[0].planes[0].storedLength == frames[0].planes[0].rawLength)
        #expect(report.failed == 0)

        try checkCorruption(in: directory)
    }

    private func checkCorruption(in directory: URL) throws {
        // One changed byte in the last plane of the last frame.
        let file = directory.appendingPathComponent(FrameStreamWriter.framesFile)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: file)
        let changed = try FrameStreamReader(directory: directory).verify()
        #expect(changed.examples == [2] && changed.failed == 1)

    }

    @Test("A stream that stopped before its end, or that lost a frame line or the end of its data, has a fault")
    func incomplete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try FrameStreamWriter(directory: directory)
        for index in 0..<2 {
            let buffer = try Self.makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { _ in 128 }
            try writer.append(buffer, time: .zero, hostSeconds: Double(index), effects: [:])
        }
        try writer.close()
        #expect(try FrameStreamReader(directory: directory).verify().frames == 2)
        let file = directory.appendingPathComponent(FrameStreamWriter.framesFile)
        let bytes = try Data(contentsOf: file)
        let index = directory.appendingPathComponent(FrameStreamWriter.indexFile)
        let lines = try Data(contentsOf: index).split(separator: 0x0A)
        for kept in [Array(lines.dropLast()), Array(lines.dropFirst())] {
            try (Data(kept.joined(separator: [0x0A])) + Data([10])).write(to: index)
            #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
        }
        try (Data(lines.joined(separator: [0x0A])) + Data([10])).write(to: index)
        try bytes.dropLast().write(to: file)
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test("A damaged index fails before invalid sizes can reach the decoder")
    func invalidIndex() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try FrameStreamWriter(directory: directory)
        let buffer = try Self.makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { _ in 128 }
        try writer.append(buffer, time: .zero, hostSeconds: 0, effects: ["portrait": true])
        try writer.close()
        let file = directory.appendingPathComponent(FrameStreamWriter.indexFile)
        let original = try String(contentsOf: file, encoding: .utf8)
        let edits = [
            (#""width":1270"#, #""width":-1"#),
            (#""pixelFormat":875704438"#, #""pixelFormat":0"#),
            (#""frames":1"#, #""frames":-1"#),
            (#""offset":0"#, #""offset":1"#),
            (#""bytesPerRow":1270"#, #""bytesPerRow":0"#),
            (#""rawLength":911860"#, #""rawLength":9223372036854775807"#),
            (#""presentationTimescale":1"#, #""presentationTimescale":0"#),
            (#""portrait":true"#, #""portrait":false"#),
            ("\n", "\n{}\n"),
        ]
        for (key, replacement) in edits {
            let changed = original.replacingOccurrences(of: key, with: replacement)
            try #require(changed != original)
            try Data(changed.utf8).write(to: file)
            #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
        }
        try Data(repeating: 65, count: RecordingLines.limit + 1).write(to: file)
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test("A recording is not written over, and a packed format is not stored")
    func refusals() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try FrameStreamWriter(directory: directory)
        #expect(throws: RecorderError.self) { _ = try FrameStreamWriter(directory: directory) }
        var packed: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &packed)
        let buffer = try #require(packed)
        #expect(throws: RecorderError.self) {
            try writer.append(buffer, time: .zero, hostSeconds: 0, effects: [:])
        }
        try writer.close()
    }

    /// The rows of each plane without the padding, read without the code of the recorder.
    private static func rows(of buffer: CVPixelBuffer, rowBytes: Int) throws -> [Data] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        // The buffer has row padding, so a copy of the complete plane would be wrong.
        #expect(CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) > rowBytes)
        return try (0..<2).map { plane in
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            var data = Data()
            for row in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                data.append(Data(bytes: base + row * stride, count: rowBytes))
            }
            return data
        }
    }

    /// A bi-planar buffer whose bytes, padding included, come from `value` by position.
    private static func makeBuffer(_ format: OSType, value: (Int) -> UInt8) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, nil, &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let bytes = base.bindMemory(to: UInt8.self, capacity: count)
            for index in 0..<count { bytes[index] = value(index) }
        }
        return buffer
    }
}
