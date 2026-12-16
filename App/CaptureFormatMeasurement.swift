@preconcurrency import AVFoundation
import os

/// Measures the frame rate and the capture time of each capture format of each camera, and reads the color of its frames. It stores no frame.
enum CaptureFormatMeasurement {
    static func run(seconds text: String) -> Never {
        guard let seconds = BenchmarkDuration.seconds(text) else {
            print("usage: --capture-formats <seconds for each format>")
            exit(2)
        }
        guard CameraCapture.waitForAccess() else {
            print("FAIL: the process has no camera permission")
            exit(1)
        }
        print("MEASURED \(Date().formatted(.iso8601)), capture formats, \(seconds) s for each format")
        print(Conditions.fixed)
        print("start: \(Conditions().text)")
        for camera in CaptureRequest.surveyDevices() {
            guard let device = AVCaptureDevice(uniqueID: camera.id) else { continue }
            print("camera: \(camera.name), \(device.deviceType.rawValue), \(device.formats.count) formats")
            for format in FormatCapture.formats(of: device) {
                let label = FormatCapture.name(format.formatDescription.dimensions)
                print(
                    "  \(label), camera format \(fourCC(format.formatDescription.mediaSubType.rawValue)): "
                        + measure(format, of: device, seconds: seconds))
            }
        }
        print("end: \(Conditions().text)")
        exit(0)
    }

    private struct Frames {
        var window: CaptureWindow
        var size = ""
        var color = ""
    }

    private static func measure(_ format: AVCaptureDevice.Format, of device: AVCaptureDevice, seconds: Double) -> String
    {
        let frames = OSAllocatedUnfairLock(initialState: Frames(window: CaptureWindow(duration: seconds)))
        let capture: FormatCapture
        do {
            capture = try FormatCapture(
                format, of: device,
                onDrop: { time in frames.withLock { $0.window.drop(at: time) } },
                onFrame: { sample in
                    let now = hostSeconds()
                    let delay = now - sample.presentationTimeStamp.seconds
                    let first = sample.imageBuffer.map { (size(of: $0), color(of: $0)) }
                    frames.withLock {
                        $0.window.append(at: now, delay: delay)
                        if $0.size.isEmpty, let first { ($0.size, $0.color) = first }
                    }
                })
        } catch { return error.localizedDescription }
        // The window starts at the first frame. A camera of a different device can need seconds for it.
        let limit = hostSeconds() + 10
        while frames.withLock({ $0.window.end == nil }), hostSeconds() < limit { Thread.sleep(forTimeInterval: 0.01) }
        guard let end = frames.withLock({ $0.window.end }) else {
            capture.stop()
            return "no frame in 10 s"
        }
        Thread.sleep(forTimeInterval: max(0, end - hostSeconds()))
        let onHostClock = capture.usesHostClock
        capture.stop()
        let result = frames.withLock { $0 }
        return report(result, onHostClock: onHostClock, configured: capture.rateConfigured)
    }

    private static func report(_ result: Frames, onHostClock: Bool, configured: Bool) -> String {
        func milliseconds(_ fraction: Double, of values: [Double]) -> String {
            FrameStatistics.percentile(values, fraction).map { String(format: "%.1f", $0 * 1000) } ?? "none"
        }
        let times = result.window.delays
        return [
            "frames \(result.size)",
            String(format: "%.1f frames in 1 s", Double(result.window.arrivals.count) / result.window.duration),
            "longest gap \(milliseconds(1, of: [result.window.longestGap ?? 0])) ms",
            "dropped by the session \(result.window.dropped)",
            "frame durations configured \(configured)",
            // The time is valid only when the capture timestamps are on the host clock.
            onHostClock
                ? "capture timestamp to callback first / p50 / p95 \(milliseconds(1, of: Array(times.prefix(1)))) / \(milliseconds(0.5, of: times)) / \(milliseconds(0.95, of: times)) ms"
                : "capture timestamps not on the host clock",
            "color \(result.color)",
        ].joined(separator: ", ")
    }

    private static func size(of buffer: CVPixelBuffer) -> String {
        "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
    }

    /// The matrix, the primaries, and the transfer function of the frame.
    private static func color(of buffer: CVPixelBuffer) -> String {
        [kCVImageBufferYCbCrMatrixKey, kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey]
            .map { CVBufferCopyAttachment(buffer, $0, nil) as? String ?? "absent" }.joined(separator: " / ")
    }

    static func fourCC(_ code: UInt32) -> String {
        String(bytes: (0..<4).map { UInt8(truncatingIfNeeded: code >> (24 - 8 * $0)) }, encoding: .ascii) ?? "\(code)"
    }
}
