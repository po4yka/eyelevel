import CoreImage
import CoreML
import CoreMedia
import CoreVideo
import Foundation

/// A private sink for the real host pipeline. No system extension receives a frame.
private final class PlayerSink: FrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private var result: CMSampleBuffer?

    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool {
        lock.withLock {
            guard result == nil else { return false }
            result = sampleBuffer
            return true
        }
    }

    func take(_ time: CMTime) throws -> CIImage {
        try lock.withLock {
            defer { result = nil }
            guard let result, result.presentationTimeStamp == time, let buffer = result.imageBuffer
            else { throw LocalFailure("Missing or stale Metal output.") }
            return CIImage(cvPixelBuffer: buffer)
        }
    }
}

final class PlayerRenderer {
    let directory: URL?
    let pipeline: Passthrough
    private let sink = PlayerSink()
    private let pool: LocalBuffers

    init(directory: URL?) throws {
        self.directory = directory
        pool = try LocalBuffers(size: .hd)
        pipeline = try Passthrough(sink: sink, proxies: directory.map { ($0, .cpuAndGPU) })
    }

    func process(_ image: CIImage, at time: CMTime, context: CIContext) throws -> CIImage {
        let buffer = try pool.take()
        let target = CGRect(x: 0, y: 0, width: VirtualCamera.width, height: VirtualCamera.height)
        let scale = min(target.width / image.extent.width, target.height / image.extent.height)
        let scaled = image.transformed(by: .init(scaleX: scale, y: scale))
        let centered = scaled.transformed(
            by: .init(
                translationX: target.midX - scaled.extent.midX, y: target.midY - scaled.extent.midY))
        let input = centered.composited(over: CIImage(color: .black).cropped(to: target))
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            CVBufferSetAttachment(buffer, key, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        }
        context.render(input, to: buffer, bounds: target, colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
        let count = pipeline.timings.completed
        pipeline.process(try LocalBuffers.sample(buffer, at: time, duration: VirtualCamera.frameDuration))
        _ = try pipeline.drain(count + 1)
        if let error = pipeline.timings.error { throw LocalFailure(error) }
        return try sink.take(time)
    }
}
