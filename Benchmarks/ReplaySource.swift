import CoreMedia
import CoreVideo
import Foundation

/// Verify the complete stream before delivering its first frame. Keep only one decoded image at a time.
struct ReplaySource: LocalFrameSource {
    let directory: URL
    let size: CaptureSize
    let seconds: Double
    func deliver(to receive: FrameReceiver) throws -> Int {
        let reader = FrameStreamReader(directory: directory)
        let report = try reader.verify()
        guard report.failed == 0, report.frames > 0 else { throw RecorderError.incomplete("Invalid replay input.") }
        let pool = try LocalBuffers(size: size)
        var first: CMTime?
        var start = 0.0
        var count = 0
        let second = try reader.verify { entry, planes in
            guard let frame = entry.frame else { return }
            let pts = CMTime(value: frame.presentationValue, timescale: frame.presentationTimescale)
            if first == nil {
                first = pts
                start = hostSeconds()
            }
            guard let first else { throw RecorderError.incomplete("Missing replay origin.") }
            let elapsed = (pts - first).seconds
            guard elapsed.isFinite, elapsed >= 0 else { throw RecorderError.incomplete("Invalid replay time.") }
            guard elapsed < seconds else { return }
            let buffer = try pool.take()
            try decode(frame, planes: planes, into: buffer)
            let deadline = start + elapsed
            Thread.sleep(forTimeInterval: max(0, deadline - hostSeconds()))
            receive(
                try LocalBuffers.sample(
                    buffer, at: CMTime(seconds: deadline, preferredTimescale: 1_000_000_000),
                    duration: VirtualCamera.frameDuration))
            count += 1
        }
        guard second.failed == 0, second.frames == report.frames else {
            throw RecorderError.incomplete("Replay changed.")
        }
        return count
    }

    private func decode(_ frame: StoredFrame, planes: [Data], into buffer: CVPixelBuffer) throws {
        guard frame.pixelFormat == VirtualCamera.pixelFormat, frame.planes[0].width == size.width,
            frame.planes[0].height == size.height, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
        else { throw RecorderError.incomplete("Replay format mismatch.") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for (index, plane) in frame.planes.enumerated() {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, index)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, index), stride >= plane.bytesPerRow else {
                throw RecorderError.incomplete("Invalid replay plane.")
            }
            try planes[index].withUnsafeBytes { bytes in
                guard let source = bytes.baseAddress else { throw RecorderError.incomplete("Empty replay data.") }
                for row in 0..<plane.height {
                    (base + row * stride).copyMemory(
                        from: source + row * plane.bytesPerRow, byteCount: plane.bytesPerRow)
                }
            }
        }
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            if let value = frame.attachments[key as String] {
                CVBufferSetAttachment(buffer, key, value as CFString, .shouldPropagate)
            }
        }
    }
}
