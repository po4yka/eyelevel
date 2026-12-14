import CoreMedia
import CoreVideo
import Foundation

enum FrameOutcome: String, CaseIterable {
    case published
    case formatMismatch
    case poolFull
    case sinkFull
}

/// Copies each captured frame without a change into an output buffer from a bounded pool and sends it to the sink.
/// shortcut: plane copy on the CPU in the capture callback, replace with the Metal crop and composite and the scheduler in the next part of work 0.1.
final class Passthrough: @unchecked Sendable {
    let timings = Timings()
    private let sink: SinkProducer
    private let pool: CVPixelBufferPool
    /// More buffers than this in flight means a consumer does not return them. The frame fails, the pool does not grow.
    private let poolLimit = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary

    init(sink: SinkProducer) {
        self.sink = sink
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, VirtualCamera.pixelBufferAttributes as CFDictionary, &pool)
        self.pool = pool!
    }

    func process(_ sampleBuffer: CMSampleBuffer) {
        let arrival = CMClockGetTime(CMClockGetHostTimeClock())
        let outcome = publish(sampleBuffer, arrival: arrival)
        timings.count(outcome)
    }

    private func publish(_ sampleBuffer: CMSampleBuffer, arrival: CMTime) -> FrameOutcome {
        guard let source = sampleBuffer.imageBuffer,
              CVPixelBufferGetPixelFormatType(source) == VirtualCamera.pixelFormat,
              CVPixelBufferGetWidth(source) == VirtualCamera.width,
              CVPixelBufferGetHeight(source) == VirtualCamera.height
        else { return .formatMismatch }

        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, poolLimit, &output) == kCVReturnSuccess, let output else {
            return .poolFull
        }

        let copyStart = ContinuousClock.now
        Self.copyPlanes(from: source, to: output)
        // The output metadata must agree with its pixels: the pixels are a copy, so the color attachments are a copy too.
        CVBufferRemoveAllAttachments(output)
        if let attachments = CVBufferCopyAttachments(source, .shouldPropagate) {
            CVBufferSetAttachments(output, attachments, .shouldPropagate)
        }
        let copyEnd = ContinuousClock.now

        guard let format = try? CMVideoFormatDescription(imageBuffer: output),
              let sample = try? CMSampleBuffer(imageBuffer: output, formatDescription: format, sampleTiming: sampleBuffer.sampleTimingInfo(at: 0)),
              sink.enqueue(sample)
        else { return .sinkFull }

        timings.record(
            captureToHost: (arrival - sampleBuffer.presentationTimeStamp).seconds,
            copy: (copyEnd - copyStart).seconds,
            enqueue: (ContinuousClock.now - copyEnd).seconds
        )
        return .published
    }

    private static func copyPlanes(from source: CVPixelBuffer, to output: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        for plane in 0 ..< CVPixelBufferGetPlaneCount(source) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane), let to = CVPixelBufferGetBaseAddressOfPlane(output, plane) else { continue }
            let fromStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let toStride = CVPixelBufferGetBytesPerRowOfPlane(output, plane)
            let rows = CVPixelBufferGetHeightOfPlane(source, plane)
            if fromStride == toStride {
                memcpy(to, from, fromStride * rows)
            } else {
                for row in 0 ..< rows {
                    memcpy(to + row * toStride, from + row * fromStride, min(fromStride, toStride))
                }
            }
        }
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
