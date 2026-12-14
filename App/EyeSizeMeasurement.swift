@preconcurrency import AVFoundation
import Vision

/// Measures the size of the eyes in pixels at each capture format of each camera. It stores no frame.
enum EyeSizeMeasurement {
    static func run(seconds text: String) -> Never {
        guard let seconds = Double(text), seconds > 0 else {
            print("usage: --eye-size <seconds for each format>")
            exit(2)
        }
        guard CameraCapture.waitForAccess() else {
            print("FAIL: the process has no camera permission")
            exit(1)
        }
        Task {
            // The revision is explicit, so that an update of the system does not change the result silently.
            let request = DetectFaceLandmarksRequest(.revision3)
            print("eye size: Vision face landmarks \(request.revision), \(seconds) s for each format")
            for camera in CameraCapture.cameras() {
                guard let device = AVCaptureDevice(uniqueID: camera.id) else { continue }
                print("camera: \(camera.name)")
                for format in formats(of: device) {
                    await measure(format, of: device, with: request, seconds: seconds)
                }
            }
            exit(0)
        }
        dispatchMain()
    }

    /// One format for each frame size: the first that supports the frame rate of the virtual camera.
    private static func formats(of device: AVCaptureDevice) -> [AVCaptureDevice.Format] {
        let rate = 1 / VirtualCamera.frameDuration.seconds
        var sizes = Set<String>()
        return device.formats.filter { format in
            // The tolerance is for a format that gives its maximum as 29.97.
            format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= rate && $0.maxFrameRate >= rate - 0.1 }
                && sizes.insert(name(format.formatDescription.dimensions)).inserted
        }
    }

    private static func name(_ size: CMVideoDimensions) -> String { "\(size.width)x\(size.height)" }

    private static func measure(
        _ format: AVCaptureDevice.Format, of device: AVCaptureDevice, with request: DetectFaceLandmarksRequest,
        seconds: Double
    ) async {
        let label = name(format.formatDescription.dimensions)
        let session = AVCaptureSession()
        let latest = LatestFrame()
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // No size key: the output gives the frame size of the format.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        output.setSampleBufferDelegate(latest, queue: latest.queue)
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input),
            session.canAddOutput(output), (try? device.lockForConfiguration()) != nil
        else {
            print("  \(label): the session cannot use the camera")
            return
        }
        session.addInput(input)
        session.addOutput(output)
        // The lock stays until the session runs, so that the session preset does not replace the format.
        device.activeFormat = format
        session.startRunning()
        device.unlockForConfiguration()

        // The window starts at the first frame. A camera of a different device can need seconds for it.
        var end = hostSeconds() + 10
        var (frames, sizes, frameSize, misses) = (0, [EyeSize](), CGSize.zero, [String: Int]())
        while hostSeconds() < end {
            guard let buffer = latest.take() else {
                try? await Task.sleep(for: .milliseconds(5))
                continue
            }
            if frames == 0 { end = hostSeconds() + seconds }
            frames += 1
            frameSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            do {
                sizes.append(try await eyeSize(in: buffer, frameSize, with: request))
            } catch {
                misses[(error as? Miss)?.rawValue ?? "Vision error: \(error.localizedDescription)", default: 0] += 1
            }
        }
        session.stopRunning()
        let causes = misses.sorted { $0.key < $1.key }.map { ", \($0.value) \($0.key)" }.joined()
        print("  \(label): " + report(frames: frames, sizes: sizes, frameSize: frameSize) + causes)
    }

    /// Why a frame gave no eye size.
    private enum Miss: String, Error {
        case noFace = "with no face"
        case manyFaces = "with more than one face"
        case noLandmarks = "with no eye landmarks"
    }

    private static func eyeSize(
        in buffer: CVPixelBuffer, _ frameSize: CGSize, with request: DetectFaceLandmarksRequest
    ) async throws -> EyeSize {
        let faces = try await request.perform(on: buffer)
        guard let face = faces.first else { throw Miss.noFace }
        guard faces.count == 1 else { throw Miss.manyFaces }
        func points(_ region: FaceObservation.Landmarks2D.Region?) -> [CGPoint] {
            region?.pointsInImageCoordinates(frameSize, origin: .upperLeft) ?? []
        }
        let marks = face.landmarks
        guard let left = points(marks?.leftPupil).first, let right = points(marks?.rightPupil).first,
            let size = EyeSize(
                leftEye: points(marks?.leftEye), rightEye: points(marks?.rightEye), leftPupil: left, rightPupil: right)
        else { throw Miss.noLandmarks }
        return size
    }

    private static func report(frames: Int, sizes: [EyeSize], frameSize: CGSize) -> String {
        func median(_ value: (EyeSize) -> Double) -> String {
            FrameStatistics.percentile(sizes.map(value), 0.5).map { String(format: "%.1f", $0) } ?? "none"
        }
        return "frames \(Int(frameSize.width))x\(Int(frameSize.height)), \(frames) read, \(sizes.count) with one face, "
            + "medians in pixels: eye width \(median(\.eyeWidth)), pupil distance \(median(\.pupilDistance)), "
            + "box of the two eyes \(median { $0.box.width }) x \(median { $0.box.height })"
    }
}

/// Holds the newest frame of a capture session. A reader that is slower than the camera thus skips frames.
private final class LatestFrame: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "eyelevel.eye-size")
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        lock.withLock { buffer = sample.imageBuffer }
    }

    func take() -> CVPixelBuffer? {
        lock.withLock {
            defer { buffer = nil }
            return buffer
        }
    }
}
