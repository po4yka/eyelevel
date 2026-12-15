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
                for format in FormatCapture.formats(of: device) {
                    await measure(format, of: device, with: request, seconds: seconds)
                }
            }
            exit(0)
        }
        dispatchMain()
    }

    private static func measure(
        _ format: AVCaptureDevice.Format, of device: AVCaptureDevice, with request: DetectFaceLandmarksRequest,
        seconds: Double
    ) async {
        let label = FormatCapture.name(format.formatDescription.dimensions)
        let latest = LatestFrame()
        guard let capture = FormatCapture(format, of: device, onFrame: { latest.put($0.imageBuffer) }) else {
            print("  \(label): the session cannot use the camera")
            return
        }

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
        capture.stop()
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

/// Holds the newest frame of a capture. A reader that is slower than the camera thus skips frames.
private final class LatestFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    func put(_ new: CVPixelBuffer?) {
        lock.withLock { buffer = new }
    }

    func take() -> CVPixelBuffer? {
        lock.withLock {
            defer { buffer = nil }
            return buffer
        }
    }
}
