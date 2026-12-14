@preconcurrency import AVFoundation

/// Reads frames from the virtual camera as a client and checks them against the source profile.
/// Run: see AGENTS.md. It runs in a second process of the host, because that process has the camera permission of the host.
enum ClientCheck {
    static func run(expectation: String) -> Never {
        guard ["neutral", "live", "slow", "pattern"].contains(expectation) else {
            print("usage: --check neutral|live|slow|pattern")
            exit(2)
        }
        guard CameraCapture.waitForAccess() else { fail("no camera permission") }
        let device = profileDevice()

        // A slow consumer: each callback holds the delivery queue for 6 frame periods, for a longer run.
        let isSlow = expectation == "slow"
        let reader = Reader(delay: isSlow ? 0.2 : 0)
        let seconds = isSlow ? 10.0 : 3.0
        read(device, with: reader, seconds: seconds)

        let (frames, wrongFormat, neutral, notPattern) = reader.lock.withLock {
            (reader.frames, reader.wrongFormat, reader.neutral, reader.notPattern)
        }
        print(
            "frames=\(frames) in \(seconds) s, wrongFormat=\(wrongFormat), neutral=\(neutral), notPattern=\(notPattern), rec709Matrix=\(reader.lock.withLock { reader.rec709 })"
        )
        // 30 FPS for 3 s is 90 frames. The session start takes part of the time. A slow consumer gets at most 5 frames in each second.
        guard frames >= (isSlow ? 10 : 45) else { fail("too few frames") }
        guard wrongFormat == 0 else { fail("frames with a wrong format") }
        let isExpected =
            switch expectation {
            case "slow": neutral == 0 && frames <= 55
            case "neutral": neutral == frames
            // Each frame has the exact values of the test pattern in the pixel format of the device.
            case "pattern": notPattern == 0
            default: neutral == 0
            }
        guard isExpected else { fail("the frames are not those of \(expectation)") }
        print("PASS: \(expectation)")
        exit(0)
    }

    private static func read(_ device: AVCaptureDevice, with reader: Reader, seconds: Double) {
        let session = AVCaptureSession()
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
        Thread.sleep(forTimeInterval: seconds)
        session.stopRunning()
    }

    /// The virtual camera, after the check of its formats against the source profile.
    private static func profileDevice() -> AVCaptureDevice {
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
        return device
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
    /// Frames that do not have the test pattern.
    var notPattern = 0
    /// Frames that reach the client with the Rec. 709 matrix attachment. The check prints the count and does not use it.
    var rec709 = 0
    private let delay: TimeInterval

    init(delay: TimeInterval) { self.delay = delay }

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
        let isPattern = TestPattern.wrongBars(in: buffer) == 0
        Thread.sleep(forTimeInterval: delay)
        lock.withLock {
            frames += 1
            if !formatOK { wrongFormat += 1 }
            if CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
                == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
            {
                rec709 += 1
            }
            if isNeutral { neutral += 1 }
            if !isPattern { notPattern += 1 }
        }
    }
}
