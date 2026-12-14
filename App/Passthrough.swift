import CoreML
import CoreMedia
import CoreVideo
import Foundation
import os

enum FrameOutcome: String, CaseIterable {
    case published
    /// Published as the source frame without correction.
    case bypassed
    /// Published as the source frame because Center Stage is active (REQ-18). The frame is not applicable for correction.
    case blocked
    case formatMismatch
    case colorUnsupported
    /// A newer frame took the place of this pending frame.
    case replaced
    /// The camera started or stopped while this frame was in work or pending.
    case stale
    case poolFull
    case renderFailed
    case sinkFull
}

/// The data of one captured frame that the stages after capture use.
private struct CapturedFrame {
    let source: CVPixelBuffer
    let timing: CMSampleTimingInfo
    let arrival: ContinuousClock.Instant
    let captureToHost: Double
}

/// Gives each captured frame to the scheduler, renders the frame that the scheduler starts, and sends it to the sink after the GPU wrote the buffer.
/// Without the proxies the generated image is the crop of the source, so the published frame is the camera frame with rounding in the box.
final class Passthrough: @unchecked Sendable {
    let timings = Timings()
    /// For a measurement: the times of each published frame.
    private let onPublished: (@Sendable (PublishedFrame) -> Void)?
    private let sink: SinkProducer
    private let renderer: FrameRenderer
    private let bypass: BypassSwitch
    /// With it, the generated image is the output of the proxy generator. Without it, it is the crop of the source.
    private let proxies: ProxyStage?
    /// The frame waits for this work, so it has the priority of the video path.
    private let inference = DispatchQueue(label: "dev.po4yka.eyelevel.inference", qos: .userInteractive)
    private let scheduler = FrameScheduler<CapturedFrame>()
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
    /// A frame from before a sleep must not be published after the wake.
    private var power: PowerEvents?

    init(
        sink: SinkProducer, bypass: BypassSwitch = BypassSwitch(),
        proxies: (directory: URL, units: MLComputeUnits)? = nil,
        onPublished: (@Sendable (PublishedFrame) -> Void)? = nil
    ) throws {
        self.sink = sink
        self.bypass = bypass
        self.onPublished = onPublished
        let renderer = try FrameRenderer()
        self.renderer = renderer
        self.proxies = try proxies.map {
            try ProxyStage(directory: $0.directory, units: $0.units, device: renderer.device)
        }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, VirtualCamera.pixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { throw RenderError.metal("no output buffer pool") }
        self.pool = pool
        power = PowerEvents { [weak self] in self?.advanceEpoch() }
    }

    /// Call at each start and stop of the camera. It also runs at each sleep and wake of the system. A frame that is in work or pending at that time is not published.
    func advanceEpoch() {
        if scheduler.advanceEpoch() { timings.count(.stale) }
    }

    /// Runs on the capture queue. It gives the frame to the scheduler and returns. When no frame is active, it also encodes the GPU work.
    func process(_ sampleBuffer: CMSampleBuffer) {
        let arrival = ContinuousClock.now
        let captureToHost = hostSeconds() - sampleBuffer.presentationTimeStamp.seconds
        guard let source = sampleBuffer.imageBuffer,
            CVPixelBufferGetPixelFormatType(source) == VirtualCamera.pixelFormat,
            CVPixelBufferGetWidth(source) == VirtualCamera.width,
            CVPixelBufferGetHeight(source) == VirtualCamera.height,
            let timing = try? sampleBuffer.sampleTimingInfo(at: 0)
        else { return timings.count(.formatMismatch) }

        let submitted = scheduler.submit(
            CapturedFrame(source: source, timing: timing, arrival: arrival, captureToHost: captureToHost))
        if submitted.replaced { timings.count(.replaced) }
        run(submitted.start)
    }

    /// Starts frames until one is in work on the GPU or the scheduler has no frame.
    private func run(_ first: ScheduledFrame<CapturedFrame>?) {
        var next = first
        while let frame = next { next = start(frame) }
    }

    /// Returns the next frame when this frame failed before the GPU work or was published in bypass. Otherwise `finish` runs when the GPU work completes, or when a step of the proxy path fails.
    /// `finish` can start the next frame on a Metal thread while this call returns. That is safe: the renderer uses no shared state after it commits the GPU work.
    private func start(_ frame: ScheduledFrame<CapturedFrame>) -> ScheduledFrame<CapturedFrame>? {
        let began = ContinuousClock.now
        let source = frame.payload.source
        // In bypass a frame has no GPU work and no inference: the source buffer is the published frame.
        if bypass.cause != nil { return complete(frame, output: source, result: .success(0)) }
        do {
            guard let output = makeOutput(like: source) else {
                timings.count(.poolFull)
                return scheduler.complete(frame.identity).next
            }
            nonisolated(unsafe) let work = (frame: frame, output: output)
            if let proxies {
                // The inference does not run on the Metal thread of the completion.
                try renderer.crop(source: source, box: box, into: proxies.crop) { [self] result in
                    inference.async { self.generate(work.frame, output: work.output, crop: result, with: proxies) }
                }
            } else {
                try renderer.render(source: source, output: output, box: box) { [self] result in
                    finish(work.frame, output: work.output, result: result)
                }
            }
            timings.record([("encode", (ContinuousClock.now - began).seconds)])
            return nil
        } catch RenderError.unsupportedColor {
            timings.count(.colorUnsupported)
            logColorOnce(source)
        } catch {
            timings.count(.renderFailed)
        }
        return scheduler.complete(frame.identity).next
    }

    /// Runs after the GPU wrote the crop: the proxy calls, then the composite of their output into the same source frame.
    private func generate(
        _ frame: ScheduledFrame<CapturedFrame>, output: CVPixelBuffer, crop: Result<Double, Error>,
        with proxies: ProxyStage
    ) {
        nonisolated(unsafe) let work = (frame: frame, output: output)
        do {
            let cropSeconds = try crop.get()
            let times = try proxies.run()
            let (source, image) = (frame.payload.source, proxies.generated)
            try renderer.render(source: source, output: output, box: box, generated: image) { [self] result in
                finish(work.frame, output: work.output, result: result.map { $0 + cropSeconds }, proxy: times)
            }
        } catch {
            finish(frame, output: output, result: .failure(error))
        }
    }

    private func makeOutput(like source: CVPixelBuffer) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        guard
            CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, poolLimit, &created)
                == kCVReturnSuccess, let output = created
        else { return nil }
        // The output metadata must agree with its pixels: the pixels keep the color of the source, so the attachments are a copy.
        CVBufferRemoveAllAttachments(output)
        if let attachments = CVBufferCopyAttachments(source, .shouldPropagate) {
            CVBufferSetAttachments(output, attachments, .shouldPropagate)
        }
        return output
    }

    /// Runs on a Metal thread after the GPU wrote the output, or on the inference queue after a failure of the proxy path. The scheduler permits the publication only for the current epoch.
    private func finish(
        _ frame: ScheduledFrame<CapturedFrame>, output: CVPixelBuffer, result: Result<Double, Error>,
        proxy: ProxyStage.Times? = nil
    ) {
        run(complete(frame, output: output, result: result, proxy: proxy))
    }

    /// Publishes the frame when the scheduler permits it, counts its outcome, and returns the next frame.
    private func complete(
        _ frame: ScheduledFrame<CapturedFrame>, output: CVPixelBuffer, result: Result<Double, Error>,
        proxy: ProxyStage.Times? = nil
    ) -> ScheduledFrame<CapturedFrame>? {
        let prepared = hostSeconds()
        var outcome: FrameOutcome = if case .failure = result { .renderFailed } else { .stale }
        let completion = scheduler.complete(frame.identity) {
            outcome = publish(frame.payload, output, result, times: (prepared, proxy))
        }
        timings.count(outcome)
        return completion.next
    }

    private func publish(
        _ frame: CapturedFrame, _ output: CVPixelBuffer, _ result: Result<Double, Error>,
        times: (prepared: Double, proxy: ProxyStage.Times?)
    ) -> FrameOutcome {
        guard case .success(let gpuSeconds) = result else { return .renderFailed }
        // The hard cut of REQ-14: a frame that was in work when the bypass started is published as its source too.
        let cause = bypass.cause
        let bypassed = cause != nil || output === frame.source
        let buffer = bypassed ? frame.source : output
        guard let format = try? CMVideoFormatDescription(imageBuffer: buffer),
            let sample = try? CMSampleBuffer(
                imageBuffer: buffer, formatDescription: format, sampleTiming: frame.timing),
            sink.enqueue(sample)
        else { return .sinkFull }
        let enqueued = hostSeconds()
        timings.record([
            ("capture to host", frame.captureToHost),
            ("GPU", gpuSeconds),
            ("host total", (ContinuousClock.now - frame.arrival).seconds),
        ])
        let timestamp = frame.timing.presentationTimeStamp
        onPublished?(
            PublishedFrame(
                timestamp: timestamp, arrival: timestamp.seconds + frame.captureToHost, prepared: times.prepared,
                enqueued: enqueued, gpuSeconds: gpuSeconds, proxy: times.proxy))
        // shortcut: a frame that started with a cause that ended before this point counts as bypassed, pass the cause of the start when the report needs each frame exact.
        return cause == .centerStage ? .blocked : bypassed ? .bypassed : .published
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
