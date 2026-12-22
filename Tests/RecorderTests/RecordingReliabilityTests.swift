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
        let tenBit = RecordingSpace.required(
            size: .fullHD, seconds: 1, pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            additionalBytes: 123)
        #expect(tenBit - RecordingSpace.reserve - 123 == 2 * (bytes - RecordingSpace.reserve))
        let invalid = RecordingSpace.required(size: .hd, seconds: 1, pixelFormat: kCVPixelFormatType_32BGRA)
        #expect(throws: RecorderError.self) { try RecordingSpace.validate(available: .max, required: invalid) }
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

    @Test(arguments: [2, 32])
    func overflowStopsCapture(slots: Int) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try RecordingSink(
            directory: directory, window: RecordingWindow(start: 0, seconds: 10),
            limit: slots * RecordingSink.minimumCharge)
        let release = DispatchSemaphore(value: 0)
        recorder.submit { { _ = release.wait(timeout: .now() + 5) } }
        for _ in 1..<slots { recorder.enqueueDrop(time: .zero, reason: "late") }
        #expect(recorder.error == nil)
        #expect(recorder.peakReservation == slots * RecordingSink.minimumCharge)
        recorder.enqueueDrop(time: .zero, reason: "late")
        release.signal()
        #expect(recorder.failure(.running)?.contains("queue full") == true)
        #expect(throws: RecorderError.self) {
            try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test func transientStall() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try sink()
        let buffer = try image()
        let release = DispatchSemaphore(value: 0)
        recorder.submit { { _ = release.wait(timeout: .now() + 5) } }
        for index in 0..<8 {
            recorder.enqueue(
                buffer, time: CMTime(value: Int64(index), timescale: 30), arrival: hostSeconds(), effects: [:])
        }
        release.signal()
        try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        let report = try FrameStreamReader(directory: directory).verify()
        #expect(report.frames == 8 && report.usable)
        #expect(recorder.peakReservation <= RecordingSink.storageLimit)
    }

    @Test func removableBacklogPreservesOrder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = RecordingStorage(label: "test.media", limit: 64 << 20, items: 64)
        let recorder = try RecordingSink(
            directory: directory, window: RecordingWindow(start: 0, seconds: 10),
            queues: (RecordingSink.storageLimit, media))
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        media.submit(to: recorder, bytes: 1) { { _ = release.wait(timeout: .now() + 10) } }
        let buffer = try image()
        for tick in 0..<30 {
            let time = CMTime(value: Int64(tick), timescale: 30)
            recorder.enqueue(buffer, time: time, arrival: hostSeconds(), effects: [:])
            if tick == 14 { recorder.enqueueDrop(time: time, reason: "late") }
        }
        let compressed = DispatchSemaphore(value: 0)
        recorder.submit { { compressed.signal() } }
        #expect(compressed.wait(timeout: .now() + 5) == .success)
        #expect(recorder.peakEncodedBytes == 31 * RecordingSink.minimumCharge + 1)
        #expect(recorder.writer.frames == 0)
        release.signal()
        try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        var framesBeforeDrop = 0
        let report = try FrameStreamReader(directory: directory).verify { entry, _ in
            if entry.dropped != nil { #expect(framesBeforeDrop == 15) }
            if let frame = entry.frame {
                #expect(frame.pts == CMTime(value: Int64(framesBeforeDrop), timescale: 30))
                framesBeforeDrop += 1
            }
        }
        #expect(report.intact && report.frames == 30 && report.dropped == 1 && !report.usable)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("prefix-30.json").path))
        #expect(media.fraction == 0)
    }

    @Test func removableBacklogExhaustionStopsCapture() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = RecordingStorage(label: "test.media", limit: RecordingSink.minimumCharge - 1, items: 1)
        let recorder = try RecordingSink(
            directory: directory, window: RecordingWindow(start: 0, seconds: 10),
            queues: (RecordingSink.storageLimit, media))
        recorder.enqueue(try image(), time: .zero, arrival: hostSeconds(), effects: [:])
        #expect(throws: RecorderError.self) {
            try recorder.finish(status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets)
        }
        #expect(recorder.error?.localizedDescription.contains("test.media queue full") == true)
        #expect(throws: RecorderError.self) { _ = try FrameStreamReader(directory: directory).verify() }
    }

    @Test func excessBytesRejectedBeforeCopy() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try sink()
        recorder.submit(bytes: RecordingSink.storageLimit + 1) {
            Issue.record("Oversized reservation must fail before capture copies the rows")
            return {}
        }
        #expect(recorder.error != nil)
        #expect(recorder.peakReservation == 0)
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
