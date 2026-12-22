import CoreML
import CoreMedia
import CoreVideo
import Foundation
import os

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
    private let profile: Timings?
    /// For a measurement: the times of each published frame.
    private let onPublished: (@Sendable (PublishedFrame) -> Void)?
    private let sink: any FrameSink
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
    private let size: CaptureSize
    private var box: RenderBox { size.box }
    // The scheduler permits only one active frame. This buffer never goes to the sink.
    private let scratch: CVPixelBuffer?
    private let stall = OSAllocatedUnfairLock(initialState: SinkStall())
    /// True when the consumer stopped reading: the extension crashed, or the system replaced it.
    var stalled: Bool { stall.withLock { $0.stalled } }
    private let log = Logger(subsystem: "dev.po4yka.eyelevel", category: "passthrough")
    private let loggedColorError = OSAllocatedUnfairLock(initialState: false)
    /// A frame from before a sleep must not be published after the wake.
    private var power: PowerEvents?

    init(
        sink: any FrameSink, bypass: BypassSwitch = BypassSwitch(), size: CaptureSize = .hd,
        proxies: (directory: URL, units: MLComputeUnits)? = nil,
        profile: Timings? = nil, onPublished: (@Sendable (PublishedFrame) -> Void)? = nil
    ) throws {
        self.size = size
        var buffer: CVPixelBuffer?
        if size != .hd {
            var attributes = VirtualCamera.pixelBufferAttributes
            attributes[kCVPixelBufferWidthKey] = size.width
            attributes[kCVPixelBufferHeightKey] = size.height
            guard
                CVPixelBufferCreate(
                    nil, size.width, size.height, VirtualCamera.pixelFormat,
                    attributes as CFDictionary, &buffer) == kCVReturnSuccess, buffer != nil
            else { throw RenderError.metal("no capture-size composite buffer") }
        }
        scratch = buffer
        self.sink = sink
        self.bypass = bypass
        self.onPublished = onPublished
        self.profile = profile
        let renderer = try FrameRenderer(profile: profile)
        self.renderer = renderer
        self.proxies = try proxies.map {
            try ProxyStage(directory: $0.directory, units: $0.units, device: renderer.device)
        }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, VirtualCamera.pixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { throw RenderError.metal("no output buffer pool") }
        self.pool = pool
        if proxies?.units == .cpuAndGPU, let stage = self.proxies {
            try inference.sync { try stage.warmUpGenerator(profile: profile) }
        }
        power = PowerEvents { [weak self] in self?.advanceEpoch() }
    }

    /// Call at each start and stop of the camera. It also runs at each sleep and wake of the system. A frame that is in work or pending at that time is not published.
    func advanceEpoch() {
        if scheduler.advanceEpoch() { timings.count(.stale) }
    }

    /// A queued successor already supersedes this input. Count it even when the scheduler is idle.
    func processCapture(_ sample: CMSampleBuffer, newerQueued: Bool) {
        if newerQueued {
            timings.count(.replaced)
        } else {
            process(sample)
        }
    }

    /// Runs on the capture queue. It gives the frame to the scheduler and returns. When no frame is active, it also encodes the GPU work.
    func process(_ sampleBuffer: CMSampleBuffer) {
        let arrival = ContinuousClock.now
        let captureToHost = hostSeconds() - sampleBuffer.presentationTimeStamp.seconds
        guard let source = sampleBuffer.imageBuffer,
            size.accepts(source),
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
        profile?.record([("scheduler", (began - frame.payload.arrival).seconds)])
        let source = frame.payload.source
        if bypass.cause != nil {
            return prepare(frame, output: source, result: .success(0), proxy: nil)
        }
        do {
            guard let output = scratch ?? makeOutput() else { return refuse(frame) }
            FrameColor.copyAttachments(from: source, to: output)
            nonisolated(unsafe) let work = (frame: frame, output: output)
            if let proxies {
                // The inference does not run on the Metal thread of the completion.
                try renderer.crop(source: source, box: box, into: proxies.crop) { [self] result in
                    inference.async { self.generate(work.frame, output: work.output, crop: result, with: proxies) }
                }
            } else {
                try renderer.render(source: source, output: output, box: box) { [self] result in
                    if case .success(let time) = result { profile?.record([("crop and composite", time)]) }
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
            profile?.record([("crop", cropSeconds)])
            let times = try proxies.run()
            profile?.record([
                ("estimator", times.estimator), ("generator", times.generator),
                ("validation", times.validation), ("copies", times.copies),
            ])
            let (source, image) = (frame.payload.source, proxies.generated)
            try renderer.render(source: source, output: output, box: box, generated: image) { [self] result in
                if case .success(let time) = result { profile?.record([("composite", time)]) }
                finish(work.frame, output: work.output, result: result.map { $0 + cropSeconds }, proxy: times)
            }
        } catch {
            if let invalid = error as? ProxyContract.InvalidOutput { profile?.fail(invalid.localizedDescription) }
            finish(frame, output: output, result: .failure(error))
        }
    }

    /// The frames that the sink did not read hold the pool, so a refused buffer is also a sign of a stopped reader.
    private func refuse(_ frame: ScheduledFrame<CapturedFrame>) -> ScheduledFrame<CapturedFrame>? {
        stall.withLock { $0.observe(accepted: false) }
        timings.count(.poolFull)
        return scheduler.complete(frame.identity).next
    }

    private func makeOutput() -> CVPixelBuffer? {
        let start = hostSeconds()
        defer { profile?.record([("output pool request", hostSeconds() - start)]) }
        var created: CVPixelBuffer?
        guard
            CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, poolLimit, &created)
                == kCVReturnSuccess, let output = created
        else { return nil }
        return output
    }

    /// Runs on a Metal thread after the GPU wrote the output, or on the inference queue after a failure of the proxy path. The scheduler permits the publication only for the current epoch.
    private func finish(
        _ frame: ScheduledFrame<CapturedFrame>, output: CVPixelBuffer, result: Result<Double, Error>,
        proxy: ProxyStage.Times? = nil
    ) {
        run(prepare(frame, output: output, result: result, proxy: proxy))
    }

    private func prepare(
        _ frame: ScheduledFrame<CapturedFrame>, output: CVPixelBuffer, result: Result<Double, Error>,
        proxy: ProxyStage.Times?
    ) -> ScheduledFrame<CapturedFrame>? {
        let source = frame.payload.source
        let original = PublicationBuffers(source: source, composite: output)
        guard size != .hd, case .success(let seconds) = result else {
            return complete(frame, buffers: original, result: result, proxy: proxy)
        }
        guard let bypassBuffer = makeOutput(), let published = source === output ? bypassBuffer : makeOutput() else {
            return refuse(frame)
        }
        nonisolated(unsafe) let buffers = PublicationBuffers(source: bypassBuffer, composite: published)
        nonisolated(unsafe) let pending = frame
        do {
            try renderer.downscale(source: source, composite: output, into: buffers) { [self] scaled in
                if case .success(let time) = scaled { profile?.record([("downscale", time)]) }
                run(complete(pending, buffers: buffers, result: scaled.map { $0 + seconds }, proxy: proxy))
            }
            return nil
        } catch {
            return complete(frame, buffers: original, result: .failure(error), proxy: proxy)
        }
    }

    /// Publishes the frame when the scheduler permits it, counts its outcome, and returns the next frame.
    private func complete(
        _ frame: ScheduledFrame<CapturedFrame>, buffers: PublicationBuffers, result: Result<Double, Error>,
        proxy: ProxyStage.Times? = nil
    ) -> ScheduledFrame<CapturedFrame>? {
        let prepared = hostSeconds()
        var outcome: FrameOutcome = if case .failure = result { .renderFailed } else { .stale }
        let completion = scheduler.complete(frame.identity) {
            outcome = publish(frame.payload, buffers, result, times: (prepared, proxy))
        }
        timings.count(outcome)
        return completion.next
    }

    private func publish(
        _ frame: CapturedFrame, _ buffers: PublicationBuffers, _ result: Result<Double, Error>,
        times: (prepared: Double, proxy: ProxyStage.Times?)
    ) -> FrameOutcome {
        guard case .success(let gpuSeconds) = result else { return .renderFailed }
        // The hard cut of REQ-14: a frame that was in work when the bypass started is published as its source too.
        let outcome: FrameOutcome = bypass.withCause { cause in
            let bypassed = cause != nil || buffers.source === buffers.composite
            let buffer = buffers.select(bypass: bypassed)
            guard let format = try? CMVideoFormatDescription(imageBuffer: buffer),
                let sample = try? CMSampleBuffer(
                    imageBuffer: buffer, formatDescription: format, sampleTiming: frame.timing),
                sink.enqueue(sample)
            else { return .sinkFull }
            return cause == .centerStage ? .blocked : bypassed ? .bypassed : .published
        }
        stall.withLock { $0.observe(accepted: outcome != .sinkFull) }
        guard outcome != .sinkFull else { return outcome }
        let enqueued = hostSeconds()
        profile?.record([
            ("sink", enqueued - times.prepared),
            ("preparation", times.prepared - (frame.timing.presentationTimeStamp.seconds + frame.captureToHost)),
        ])
        timings.record([
            ("capture to host", frame.captureToHost),
            ("GPU", gpuSeconds),
            ("host total", (ContinuousClock.now - frame.arrival).seconds),
        ])
        let timestamp = frame.timing.presentationTimeStamp
        onPublished?(
            PublishedFrame(
                timestamp: timestamp, arrival: timestamp.seconds + frame.captureToHost, prepared: times.prepared,
                enqueued: enqueued, gpuSeconds: gpuSeconds, proxy: times.proxy, source: outcome != .published))
        return outcome
    }

    private func logColorOnce(_ source: CVPixelBuffer) {
        guard
            loggedColorError.withLock({ logged in
                defer { logged = true }
                return !logged
            })
        else { return }
        let description = CaptureColor.description(of: source)
        log.error("Unsupported frame color: \(description, privacy: .public)")
    }
}

extension Duration {
    fileprivate var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}

extension Passthrough {
    func deliver(_ source: any LocalFrameSource, verifyDelivery: Bool) throws -> Int {
        try source.deliver(to: process) { submitted in
            // Keep one active frame and one pending frame. Never pace live input this way.
            if verifyDelivery && submitted >= 2 { try waitForCompletion(submitted - 1) }
        }
    }

    func drain(_ count: Int) throws -> TimingSummary {
        try waitForCompletion(count)
        return timings.summary()
    }

    private func waitForCompletion(_ count: Int) throws {
        let deadline = hostSeconds() + 10
        while timings.completed < count {
            guard hostSeconds() < deadline else { throw LocalFailure("Pipeline drain timeout.") }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
}
