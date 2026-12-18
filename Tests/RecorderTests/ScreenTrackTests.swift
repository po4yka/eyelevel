import CoreMedia
import Foundation
import ScreenCaptureKit
import Testing

struct ScreenTrackTests {
    @Test func hostClock() throws {
        let ticks = CMClockConvertHostTimeToSystemUnits(CMTime(value: 3, timescale: 1))
        func read(_ status: SCFrameStatus, image: Bool = true, arrival: Double = 3.4, after: CMTime? = nil) throws
            -> CMTime?
        {
            try ScreenRecorder.displayTime(
                [.status: NSNumber(value: status.rawValue), .displayTime: NSNumber(value: ticks)],
                hasImage: image, arrival: arrival, previous: after)
        }
        let stamp = try #require(try read(.complete))
        #expect(abs(stamp.seconds - 3) < 0.000001)
        #expect(try read(.started) == stamp)
        #expect(try read(.idle, image: false) == nil)
        #expect(try read(.started, image: false) == nil)
        #expect(throws: RecorderError.self) { try read(.complete, after: stamp) }
        #expect(throws: RecorderError.self) { try read(.complete, arrival: 2.9) }
        #expect(throws: RecorderError.self) { try read(.complete, image: false) }
        for status in [SCFrameStatus.blank, .suspended, .stopped] {
            #expect(throws: RecorderError.self) { try read(status) }
        }
        #expect(throws: RecorderError.self) {
            try ScreenRecorder.displayTime(
                [.status: SCFrameStatus.complete.rawValue], hasImage: true, arrival: 4, previous: nil)
        }
    }

    @Test func displayGeometry() {
        #expect(ScreenTrack.size(3840, 2160) == (1280, 720))
        #expect(ScreenTrack.size(1440, 2560) == (720, 1280))
        #expect(ScreenTrack.size(800, 600) == (800, 600))
    }
}
