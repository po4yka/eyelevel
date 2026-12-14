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

        let reader = try FrameStreamReader(directory: directory)
        #expect(reader.entries.count == 5 && reader.entries[1].dropped?.reason == "late")
        #expect(reader.structureFaults().isEmpty)
        for (frame, buffer) in zip(reader.frames, buffers) {
            // 1270 samples in each row of each plane: luma, and 635 pairs of chroma. The 10-bit format has two bytes for each.
            let rowBytes = frame.index == 2 ? 2540 : 1270
            #expect(frame.planes.map(\.rawLength) == [rowBytes * 718, rowBytes * 359])
            #expect(try reader.planes(of: frame) == Self.rows(of: buffer, rowBytes: rowBytes))
            #expect(frame.pixelFormat == CVPixelBufferGetPixelFormatType(buffer))
            #expect(frame.planes.map(\.bytesPerRow) == [rowBytes, rowBytes])
            #expect(frame.presentationTimescale == 30000 && frame.hostSeconds == Double(frame.index))
        }
        #expect(reader.frames[1].presentationValue == 1001 && reader.frames[1].effects == ["portrait": true])
        #expect(reader.frames[0].planes[0].storedLength == reader.frames[0].planes[0].rawLength)
        #expect(reader.framesThatFailVerification().isEmpty)

        // One changed byte in the last plane of the last frame.
        let file = directory.appendingPathComponent(FrameStreamWriter.framesFile)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: file)
        let changed = try FrameStreamReader(directory: directory)
        #expect(changed.framesThatFailVerification() == [2] && changed.structureFaults().isEmpty)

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
        #expect(try FrameStreamReader(directory: directory).structureFaults().isEmpty)
        let file = directory.appendingPathComponent(FrameStreamWriter.framesFile)
        let bytes = try Data(contentsOf: file)
        let index = directory.appendingPathComponent(FrameStreamWriter.indexFile)
        let lines = try Data(contentsOf: index).split(separator: 0x0A)
        for kept in [Array(lines.dropLast()), Array(lines.dropFirst())] {
            try Data(kept.joined(separator: [0x0A])).write(to: index)
            #expect(try !FrameStreamReader(directory: directory).structureFaults().isEmpty)
        }
        try Data(lines.joined(separator: [0x0A])).write(to: index)
        try bytes.dropLast().write(to: file)
        #expect(try !FrameStreamReader(directory: directory).structureFaults().isEmpty)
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
