import AVFoundation
import Foundation
import Testing

struct RecordingSinkTests {
    @Test("The camera callbacks can release the sink and the camera without a retain cycle")
    func lifetime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        weak var savedSink: RecordingSink?
        weak var savedCapture: CameraCapture?
        try autoreleasepool {
            let sink = try RecordingSink(directory: directory, window: RecordingWindow(start: 0, seconds: 1))
            let capture = sink.makeCapture()
            savedSink = sink
            savedCapture = capture
            try sink.writer.close()
            withExtendedLifetime(capture) {
                #expect(savedSink != nil)
                #expect(savedCapture != nil)
            }
        }
        #expect(savedCapture == nil)
        #expect(savedSink == nil)
    }
}
