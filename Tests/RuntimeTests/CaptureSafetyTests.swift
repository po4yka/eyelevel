@preconcurrency import AVFoundation
import Testing

struct CaptureSafetyTests {
    @Test func configuration() throws {
        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        try session.attachOutput(output)
        #expect(throws: CaptureError.self) { try session.attachOutput(output) }
        #expect(session.outputs.count == 1)
    }

    @Test func readiness() throws {
        #expect(throws: CaptureError.self) {
            try CameraReadiness.wait(until: hostSeconds()) {
                CameraReadiness.problem(connected: true, suspended: false, busy: true)
            }
        }
        try CameraReadiness.wait(until: hostSeconds()) { nil }
        #expect(CameraReadiness.problem(connected: false, suspended: false, busy: false) != nil)
        #expect(CameraReadiness.problem(connected: true, suspended: true, busy: false) != nil)
        #expect(CameraReadiness.problem(connected: true, suspended: false, busy: true) != nil)
        #expect(CameraReadiness.problem(connected: true, suspended: false, busy: false) == nil)
    }

    @Test func drain() {
        let queue = DispatchQueue(label: "client.drain.test")
        let finished = DispatchSemaphore(value: 0)
        let output = AVCaptureVideoDataOutput()
        queue.async {
            Thread.sleep(forTimeInterval: 0.03)
            finished.signal()
        }
        CameraClient.drain(output, queue: queue)
        #expect(finished.wait(timeout: .now()) == .success)
    }

    @Test func propertySize() {
        for bytes: UInt32 in [0, 3, 5, .max - 3] {
            let values = PropertyBuffer.read(UInt32.self, bytes: bytes) { _, _ in
                Issue.record("Invalid capacity reached the property reader.")
                return -1
            }
            #expect(values.isEmpty)
        }
        for count: UInt32 in [3, 12] {
            let values = PropertyBuffer.read(UInt32.self, bytes: 8) { _, used in
                used = count
                return 0
            }
            #expect(values.isEmpty)
        }
        let values = PropertyBuffer.read(UInt32.self, bytes: 8) { buffer, used in
            buffer.storeBytes(of: UInt32(19), as: UInt32.self)
            used = 4
            return 0
        }
        #expect(values == [19])
    }
}
