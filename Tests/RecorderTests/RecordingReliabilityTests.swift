import CoreMedia
import CoreVideo
import Foundation
import Testing

struct RecordingReliabilityTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func image() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 32, 24, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        return try #require(buffer)
    }

    private func sink() throws -> RecordingSink {
        try RecordingSink(directory: directory, window: RecordingWindow(start: 0, seconds: 10))
    }

    @Test func reserve() throws {
        let bytes = RecordingSpace.required(size: .fullHD, seconds: 1)
        #expect(bytes == 1920 * 1080 * 3 / 2 * 30 + RecordingSpace.reserve)
        try RecordingSpace.validate(available: bytes, required: bytes)
        #expect(throws: RecorderError.self) { try RecordingSpace.validate(available: bytes - 1, required: bytes) }
        try RecordingSpace.check(directory, required: 1)
    }

    @Test func drainBeforeClose() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try sink()
        let buffer = try image()
        for index in 0...1 {
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            for plane in 0..<2 {
                let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
                let span =
                    CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
                memset(base, Int32(10 + index), span)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            recorder.enqueue(
                buffer, time: CMTime(value: Int64(index), timescale: 30), arrival: hostSeconds(), effects: [:])
        }
        try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        var values: [UInt8] = []
        let report = try FrameStreamReader(directory: directory).verify { entry, planes in
            if entry.frame != nil { values.append(planes[0][0]) }
        }
        #expect(values == [10, 11])
        #expect(report.usable)
        #expect(recorder.appendSeconds.count == 2)
    }

    @Test func overflowStopsCapture() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try sink()
        let release = DispatchSemaphore(value: 0)
        recorder.submit { { _ = release.wait(timeout: .now() + 5) } }
        recorder.enqueueDrop(time: .zero, reason: "late")
        recorder.enqueueDrop(time: .zero, reason: "late")
        release.signal()
        #expect(recorder.failure(.running)?.contains("queue full") == true)
        #expect(throws: RecorderError.self) {
            try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test func failedWorkerCannotSeal() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try sink()
        recorder.submit { { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(throws: RecorderError.self) {
            try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test(arguments: ["drop", "gap", "repeat", "effects", "single"])
    func intactButUnusable(reason: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try FrameStreamWriter(directory: directory)
        let buffer = try image()
        try writer.append(buffer, time: .zero, hostSeconds: 0, effects: [:])
        if reason == "drop" { try writer.appendDrop(time: .zero, reason: "late") }
        let ticks: Int64 = reason == "gap" ? 2 : (reason == "repeat" ? 0 : 1)
        if reason != "single" {
            try writer.append(
                buffer, time: CMTime(value: ticks, timescale: 30), hostSeconds: 1,
                effects: reason == "effects" ? ["portrait": true] : [:])
        }
        try writer.close()
        let report = try FrameStreamReader(directory: directory).verify()
        #expect(report.intact)
        #expect(!report.usable)
        #expect(report.captureReport.contains("capture FAIL"))
    }
}
