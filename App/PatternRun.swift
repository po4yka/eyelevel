@preconcurrency import AVFoundation

/// Publishes the test pattern to the sink in the pixel format of the source profile, without a camera. Client check `pattern` and a call client read it.
enum PatternRun {
    static func run(seconds text: String) -> Never {
        guard let seconds = Double(text), seconds > 0 else {
            print("usage: --pattern <seconds>")
            exit(2)
        }
        // The sink is a device of the camera system, so the process needs the camera permission.
        _ = CameraCapture.waitForAccess()
        guard
            let buffer = TestPattern.makeBuffer(
                format: VirtualCamera.pixelFormat, width: VirtualCamera.width, height: VirtualCamera.height,
                attributes: VirtualCamera.pixelBufferAttributes),
            let format = try? CMVideoFormatDescription(imageBuffer: buffer)
        else {
            print("FAIL: the pixel format of the source profile is not a format of the test pattern")
            exit(1)
        }
        let sink = SinkProducer()
        do {
            try sink.start()
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        let end = hostSeconds() + seconds
        var (accepted, refused) = (0, 0)
        while hostSeconds() < end {
            let timing = CMSampleTimingInfo(
                duration: VirtualCamera.frameDuration,
                presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
            // The buffer does not change, so each frame uses it.
            if let sample = try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing),
                sink.enqueue(sample)
            {
                accepted += 1
            } else {
                refused += 1
            }
            Thread.sleep(forTimeInterval: VirtualCamera.frameDuration.seconds)
        }
        sink.stop()
        print("test pattern: \(accepted) frames accepted by the sink, \(refused) refused")
        exit(0)
    }
}
