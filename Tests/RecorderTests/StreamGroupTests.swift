import CoreMedia
import CoreVideo
import Foundation
import Testing

struct StreamGroupTests {
    @Test func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try SyntheticRig.write(to: directory)
        let pairs = try FlashDetector.analyze(directory)
        #expect(pairs.count == 3)
        let delta = pairs[2].relative(to: pairs[0])
        #expect(abs(delta.offset - 124.0 / 60000) < 0.000001)
        #expect(abs(delta.drift - 18.0 / 60000) < 0.000001)
        let path = try Passthrough(sink: LocalSink(checkPixels: false))
        let input = ReplaySource(directory: directory.appendingPathComponent("a"), size: .hd, seconds: 1)
        let count = try path.deliver(input, verifyDelivery: true)
        let result = try path.drain(count)
        #expect(count == 16)
        #expect(result.outcomes[.published] == count)
        #expect(result.outcomes[.replaced] == nil)
        #expect(result.outcomes[.colorUnsupported] == nil)
        let file = directory.appendingPathComponent("b/frames.bin")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 23)
        try handle.close()
        #expect(throws: (any Error).self) { try StreamGroup.verify(directory) }
    }

    @Test func incomplete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try StreamGroup(directory: directory)
        #expect(throws: RecorderError.self) { try group.close() }
        #expect(throws: (any Error).self) { try StreamGroup.verify(directory) }
        #expect(throws: (any Error).self) { try StreamGroup(directory: directory) }
    }

    @Test func ambiguous() throws {
        for series in [[50, 50], [50, 200, 50], [50, 220, 220, 50, 220, 220, 50, 220], [50, 200, 200]] {
            #expect(throws: RecorderError.self) {
                var detector = FlashDetector()
                for (i, mean) in series.enumerated() { try detector.add(time: Double(i), mean: Double(mean)) }
                _ = try detector.finish()
            }
        }
        var detector = FlashDetector()
        for (i, mean) in [50, 55, 49, 130, 120, 49, 60, 150, 160, 57].enumerated() {
            try detector.add(time: Double(i), mean: Double(mean))
        }
        #expect(try detector.finish().first == 3)
        #expect(try detector.finish().last == 7)
    }
}

extension StreamGroupTests {
    @Test func foreignStream() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = try LocalBuffers(size: .hd)
        let buffer = try pool.take()
        try SyntheticSource.paint(buffer, token: 5)
        let sample = try LocalBuffers.sample(buffer, at: .zero, duration: VirtualCamera.frameDuration)
        for name in ["first", "second"] {
            let group = try StreamGroup(directory: root.appendingPathComponent(name))
            for stream in 0..<3 { try group.append(sample, stream: stream, at: 0) }
            try group.close()
            #expect(try StreamGroup.verify(group.directory).sessionID == group.id)
        }
        let directory = root.appendingPathComponent("first")
        let missing = directory.appendingPathComponent("a")
        try FileManager.default.moveItem(at: missing, to: root.appendingPathComponent("removed"))
        #expect(throws: (any Error).self) { try StreamGroup.verify(directory) }
        try FileManager.default.moveItem(at: root.appendingPathComponent("second/a"), to: missing)
        #expect(throws: RecorderError.self) { try StreamGroup.verify(directory) }
    }

    @Test func abortOnWriteError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try StreamGroup(directory: root)
        var image: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &image) == kCVReturnSuccess)
        let unsupported = try LocalBuffers.sample(try #require(image), at: .zero, duration: VirtualCamera.frameDuration)
        #expect(throws: RecorderError.self) { try group.append(unsupported, stream: 0, at: 1) }
        let valid = try LocalBuffers.sample(
            LocalBuffers(size: .hd).take(), at: .zero, duration: VirtualCamera.frameDuration)
        #expect(throws: RecorderError.self) { try group.append(valid, stream: 1, at: 1) }
        #expect(throws: RecorderError.self) { try group.close() }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(StreamGroup.file).path))
    }
}
