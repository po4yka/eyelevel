import CoreMedia
import CoreVideo
import Foundation
import os

enum FrameOutcome: String, CaseIterable {
    case published
    case formatMismatch
    case colorUnsupported
    case poolFull
    case renderFailed
    case sinkFull
}

/// Renders each captured frame into an output buffer from a bounded pool and sends it to the sink after the GPU wrote the buffer.
/// The generated image is the crop of the source, so the published frame is the camera frame with rounding in the box.
/// shortcut: no scheduler, the pool limit is the only bound of the frames in flight. Replace with one active and one pending frame (ARCHITECTURE.md section 3.2).
final class Passthrough: @unchecked Sendable {
    let timings = Timings()
    private let sink: SinkProducer
    private let renderer: FrameRenderer
    private let pool: CVPixelBufferPool
    /// More buffers than this in flight means a consumer does not return them. The frame fails, the pool does not grow.
    private let poolLimit = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary
    /// Proxy for the eye region: a box of the crop size in the center of the frame.
    private let box = RenderBox(
        x: (VirtualCamera.width - FrameRenderer.cropWidth) / 2,
        y: (VirtualCamera.height - FrameRenderer.cropHeight) / 2,
        width: FrameRenderer.cropWidth,
        height: FrameRenderer.cropHeight
    )
    private let log = Logger(subsystem: "dev.po4yka.eyelevel", category: "passthrough")
    private let loggedColorError = OSAllocatedUnfairLock(initialState: false)

    init(sink: SinkProducer) throws {
        self.sink = sink
        renderer = try FrameRenderer()
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, VirtualCamera.pixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { throw RenderError.metal("no output buffer pool") }
        self.pool = pool
    }

    /// Runs on the capture queue. It encodes the GPU work and returns. The frame is published in the completion of the GPU work.
    func process(_ sampleBuffer: CMSampleBuffer) {
        let arrival = ContinuousClock.now
        let captureToHost = (CMClockGetTime(CMClockGetHostTimeClock()) - sampleBuffer.presentationTimeStamp).seconds
        guard let source = sampleBuffer.imageBuffer,
            CVPixelBufferGetPixelFormatType(source) == VirtualCamera.pixelFormat,
            CVPixelBufferGetWidth(source) == VirtualCamera.width,
            CVPixelBufferGetHeight(source) == VirtualCamera.height,
            let timing = try? sampleBuffer.sampleTimingInfo(at: 0)
        else { return timings.count(.formatMismatch) }

        var created: CVPixelBuffer?
        guard
            CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, poolLimit, &created)
                == kCVReturnSuccess, let output = created
        else {
            return timings.count(.poolFull)
        }
        // The output metadata must agree with its pixels: the pixels keep the color of the source, so the attachments are a copy.
        CVBufferRemoveAllAttachments(output)
        if let attachments = CVBufferCopyAttachments(source, .shouldPropagate) {
            CVBufferSetAttachments(output, attachments, .shouldPropagate)
        }

        nonisolated(unsafe) let published = output
        do {
            try renderer.render(source: source, output: output, box: box) { [timings, sink] result in
                guard case .success(let gpuSeconds) = result else { return timings.count(.renderFailed) }
                guard let format = try? CMVideoFormatDescription(imageBuffer: published),
                    let sample = try? CMSampleBuffer(
                        imageBuffer: published, formatDescription: format, sampleTiming: timing),
                    sink.enqueue(sample)
                else { return timings.count(.sinkFull) }
                timings.record([
                    ("capture to host", captureToHost),
                    ("GPU", gpuSeconds),
                    ("host total", (ContinuousClock.now - arrival).seconds),
                ])
                timings.count(.published)
            }
            timings.record([("encode", (ContinuousClock.now - arrival).seconds)])
        } catch RenderError.unsupportedColor {
            timings.count(.colorUnsupported)
            logColorOnce(source)
        } catch {
            timings.count(.renderFailed)
        }
    }

    private func logColorOnce(_ source: CVPixelBuffer) {
        guard
            loggedColorError.withLock({ logged in
                defer { logged = true }
                return !logged
            })
        else { return }
        let attachments = CVBufferCopyAttachments(source, .shouldPropagate) as? [String: Any] ?? [:]
        log.error("Unsupported frame color. Attachments: \(String(describing: attachments), privacy: .public)")
    }
}

extension Duration {
    fileprivate var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
