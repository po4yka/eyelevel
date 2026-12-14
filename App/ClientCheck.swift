@preconcurrency import AVFoundation

/// Reads frames from the virtual camera as a client and checks them against the source profile.
/// Run: see AGENTS.md. It runs in a second process of the host, because that process has the camera permission of the host.
enum ClientCheck {
    static func run(expectation: String) -> Never {
        guard ["neutral", "live"].contains(expectation) else {
            print("usage: --check neutral|live")
            exit(2)
        }
        let granted = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in granted.signal() }
        granted.wait()
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            fail("no camera permission")
        }
        guard let device = AVCaptureDevice(uniqueID: VirtualCamera.deviceID.uuidString) else {
            fail("the virtual camera is not visible to AVFoundation")
        }
        let dimensions = device.formats.map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) }
        let subtype = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        let rates = device.activeFormat.videoSupportedFrameRateRanges.map {
            [$0.minFrameDuration, $0.maxFrameDuration]
        }
        guard subtype == VirtualCamera.pixelFormat,
            rates == [[VirtualCamera.frameDuration, VirtualCamera.frameDuration]]
        else {
            fail("the device format has subtype \(subtype) and frame durations \(rates)")
        }
        guard dimensions.count == 1, dimensions[0].width == VirtualCamera.width,
            dimensions[0].height == VirtualCamera.height
        else {
            fail(
                "the device formats are \(dimensions), expected one format of \(VirtualCamera.width) x \(VirtualCamera.height)"
            )
        }

        let session = AVCaptureSession()
        let reader = Reader()
        let output = AVCaptureVideoDataOutput()
        // AVFoundation converts frames to its own default format. The pixel format of the device is checked above, on the device format.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        output.setSampleBufferDelegate(reader, queue: DispatchQueue(label: "check"))
        do {
            try session.addInput(AVCaptureDeviceInput(device: device))
        } catch {
            fail("cannot open the virtual camera: \(error.localizedDescription)")
        }
        session.addOutput(output)
        session.startRunning()
        let seconds = 3.0
        Thread.sleep(forTimeInterval: seconds)
        session.stopRunning()

        let (frames, wrongFormat, neutral) = reader.lock.withLock {
            (reader.frames, reader.wrongFormat, reader.neutral)
        }
        print("frames=\(frames) in \(seconds) s, wrongFormat=\(wrongFormat), neutral=\(neutral)")
        // 30 FPS for 3 s is 90 frames. The session start takes part of the time.
        guard frames >= 45 else { fail("too few frames") }
        guard wrongFormat == 0 else { fail("frames with a wrong format") }
        switch expectation {
        case "neutral": guard neutral == frames else { fail("expected only neutral frames") }
        default: guard neutral == 0 else { fail("expected only live frames") }
        }
        print("PASS: \(expectation)")
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        print("FAIL: \(message)")
        exit(1)
    }
}

private final class Reader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let lock = NSLock()
    var frames = 0
    var wrongFormat = 0
    var neutral = 0

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard let buffer = sampleBuffer.imageBuffer else { return }
        let formatOK =
            CVPixelBufferGetPixelFormatType(buffer) == VirtualCamera.pixelFormat
            && CVPixelBufferGetWidth(buffer) == VirtualCamera.width
            && CVPixelBufferGetHeight(buffer) == VirtualCamera.height
        var isNeutral = false
        if formatOK {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                let pixels = luma.assumingMemoryBound(to: UInt8.self)
                // The neutral frame has luma 16 in each pixel. A grid of samples is sufficient to tell it from camera video.
                isNeutral = Swift.stride(from: 0, to: VirtualCamera.height, by: 40).allSatisfy { y in
                    Swift.stride(from: 0, to: VirtualCamera.width, by: 40).allSatisfy { x in
                        pixels[y * stride + x] == 16
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        lock.withLock {
            frames += 1
            if !formatOK { wrongFormat += 1 }
            if isNeutral { neutral += 1 }
        }
    }
}
