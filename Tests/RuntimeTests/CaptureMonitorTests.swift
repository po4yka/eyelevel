import CoreVideo
import Foundation
import Testing

struct CaptureMonitorTests {
    @Test func stopOrder() {
        let bypass = BypassSwitch()
        let monitor = CaptureMonitor { bypass.set(.centerStage, $0["centerStage"] == true) }
        monitor.refresh { ["centerStage": true] }
        monitor.stop {
            monitor.refresh { ["centerStage": false] }
            #expect(bypass.cause == .centerStage)
        }
        #expect(bypass.cause == nil)
    }

    @Test func oldObservation() {
        let bypass = BypassSwitch()
        let old = CaptureMonitor { bypass.set(.centerStage, $0["centerStage"] == true) }
        let next = CaptureMonitor { bypass.set(.centerStage, $0["centerStage"] == true) }
        old.refresh {
            old.stop()
            next.refresh { ["centerStage": true] }
            return ["centerStage": false]
        }
        #expect(bypass.cause == .centerStage)
        #expect(old.effects.isEmpty)
        next.refresh {
            next.refresh { ["centerStage": false] }
            return ["centerStage": true]
        }
        #expect(bypass.cause == nil)
        next.stop()
        next.refresh { ["centerStage": true] }
        #expect(bypass.cause == nil)
    }

    @Test func health() {
        let monitor = CaptureMonitor()
        #expect(monitor.status(running: false, now: 0) == .failed("The camera session stopped."))
        #expect(monitor.status(running: true, now: 1) == .waiting)
        #expect(monitor.status(running: true, now: 11) == .failed("The camera did not supply a frame for 10 seconds."))
        monitor.frame(at: 12)
        #expect(monitor.status(running: true, now: 13) == .running)
        monitor.interrupt(true)
        #expect(monitor.status(running: false, now: 99) == .interrupted)
        monitor.interrupt(false)
        #expect(monitor.status(running: true, now: 100) == .waiting)
        monitor.frame(at: 101)
        #expect(monitor.status(running: true, now: 101) == .running)
        #expect(monitor.status(running: true, now: 111) == .failed("The camera did not supply a frame for 10 seconds."))
        monitor.fail("Disconnected")
        #expect(monitor.status(running: false, now: 112) == .failed("Disconnected"))
    }

    @Test func colorPrivacy() throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &buffer)
        try #require(status == kCVReturnSuccess)
        let image = try #require(buffer)
        CVBufferSetAttachment(image, "vendor" as CFString, "private" as CFString, .shouldPropagate)
        CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, "private" as CFString, .shouldPropagate)
        CVBufferSetAttachment(
            image, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        let description = CaptureColor.description(of: image)
        #expect(!description.contains("private"))
        #expect(description.contains("matrix other"))
        #expect(description.contains(kCVImageBufferColorPrimaries_ITU_R_709_2 as String))
    }
}
