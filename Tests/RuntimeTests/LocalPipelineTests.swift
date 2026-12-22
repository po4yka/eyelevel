import CoreMedia
import CoreVideo
import Foundation
import Testing

struct LocalPipelineTests {
    private func sample(_ pool: LocalBuffers, _ id: UInt32) throws -> CMSampleBuffer {
        let buffer = try pool.take()
        try SyntheticSource.paint(buffer, token: id)
        return try LocalBuffers.sample(
            buffer, at: CMTime(value: Int64(id), timescale: 60000), duration: VirtualCamera.frameDuration)
    }

    @Test func identity() throws {
        let pool = try LocalBuffers(size: .hd)
        let sample = try sample(pool, 0x55AA_ABCD)
        let sink = LocalSink()
        #expect(sink.enqueue(sample))
        #expect(!sink.enqueue(sample))
        let image = try #require(sample.imageBuffer)
        let mixed = try LocalBuffers.sample(
            image, at: CMTime(value: 0x55AA_ABCE, timescale: 60000), duration: VirtualCamera.frameDuration)
        #expect(!sink.enqueue(mixed))
        #expect(sink.snapshot.invalid == 2)
    }

    @Test func pressureAndRecovery() throws {
        let pool = try LocalBuffers(size: .hd)
        var held = try (0..<4).map { _ in try pool.take() }
        #expect(throws: LocalFailure.self) { try pool.take() }
        held.removeAll()
        let sink = LocalSink()
        let profile = Timings()
        let path = try Passthrough(sink: sink, profile: profile)
        let bad = try sample(pool, 1)
        CVBufferRemoveAllAttachments(try #require(bad.imageBuffer))
        path.process(bad)
        path.process(try sample(pool, 2))
        let result = try path.drain(2)
        #expect(result.outcomes[.colorUnsupported] == 1)
        #expect(result.outcomes[.published] == 1)
        #expect(sink.snapshot.accepted == 1)
    }

    @Test func stress() throws {
        let scheduler = FrameScheduler<Int>()
        var current = try #require(scheduler.submit(0).start)
        for burst in 1...1000 {
            for offset in 1...100 {
                let submission = scheduler.submit((burst - 1) * 100 + offset)
                #expect(submission.start == nil && submission.replaced == (offset != 1))
            }
            current = try #require(scheduler.complete(current.identity).next)
            #expect(current.payload == burst * 100)
        }
        #expect(scheduler.complete(current.identity).next == nil)
    }

    @Test func publicationAndRecovery() throws {
        let pool = try LocalBuffers(size: .fullHD)
        let sink = LocalSink(input: .fullHD)
        let bypass = BypassSwitch()
        let profile = Timings()
        let path = try Passthrough(sink: sink, bypass: bypass, size: .fullHD, profile: profile)
        for id in 1...12 {
            bypass.set(.user, id.isMultiple(of: 2))
            path.process(try sample(pool, UInt32(id)))
            _ = try path.drain(id)
            path.advanceEpoch()
        }
        let result = path.timings.summary()
        #expect(result.outcomes[.bypassed] == 6 && result.outcomes[.published] == 6)
        #expect(profile.summary().stages.first { $0.name == "downscale" }?.count == 12)
        #expect(sink.snapshot.accepted == 12 && sink.snapshot.invalid == 0)
    }
}

extension LocalPipelineTests {
    @Test func switchDuringGPUCompletion() throws {
        let pool = try LocalBuffers(size: .fullHD)
        let sink = LocalSink(input: .fullHD)
        let bypass = BypassSwitch()
        let ready = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let profile = Timings { name in
            if name == "downscale" {
                ready.signal()
                _ = resume.wait(timeout: .now() + 5)
            }
        }
        let path = try Passthrough(sink: sink, bypass: bypass, size: .fullHD, profile: profile)
        path.process(try sample(pool, 1))
        try #require(ready.wait(timeout: .now() + 5) == .success)
        bypass.set(.user, true)
        resume.signal()
        #expect(try path.drain(1).outcomes[.bypassed] == 1)
        path.process(try sample(pool, 2))
        try #require(ready.wait(timeout: .now() + 5) == .success)
        path.advanceEpoch()
        resume.signal()
        #expect(try path.drain(2).outcomes[.stale] == 1)
        #expect(sink.snapshot.accepted == 1)
    }

    @Test func boundedStatistics() {
        var memory = MemorySampler.Samples()
        for value: UInt64 in [8, 10, 12, 10, 10, 13] { memory.add(value) }
        #expect(memory.peak == 13 && memory.longest == 2)
        let times = Timings()
        for index in 1...1000 { times.record([("GPU", Double(index))]) }
        let sample = times.summary().stages.first
        #expect(sample?.first == 1000 && sample?.count == 1000 && sample?.p99 == 991000)
    }
}

extension LocalPipelineTests {
    @Test func wrongCrop() throws {
        let buffer = try LocalBuffers(size: .hd).take()
        try SyntheticSource.paint(buffer, token: 0)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            memset(base + 360 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + 544, 235, 6)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let image = try LocalBuffers.sample(buffer, at: .zero, duration: VirtualCamera.frameDuration)
        #expect(!LocalSink().enqueue(image))
    }

    private final class Consumer: FrameSink, @unchecked Sendable {
        private let lock = NSLock()
        private var held: [CMSampleBuffer] = []
        func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool {
            lock.withLock {
                guard held.count < 6 else { return false }
                held.append(sampleBuffer)
                return true
            }
        }
        func release() { lock.withLock { held.removeAll() } }
    }

    @Test func slowConsumer() throws {
        let pool = try LocalBuffers(size: .hd)
        let sink = Consumer()
        let path = try Passthrough(sink: sink)
        for i in 1...7 {
            path.process(try sample(pool, UInt32(i)))
            _ = try path.drain(i)
        }
        #expect(path.timings.summary().outcomes[.poolFull] == 1)
        sink.release()
        path.process(try sample(pool, 8))
        #expect(try path.drain(8).outcomes[.published] == 7)
    }

    /// The pool is empty before the sink refuses a frame, and that must count as a stopped reader.
    @Test(arguments: CaptureSize.allCases) func stoppedConsumer(size: CaptureSize) throws {
        let pool = try LocalBuffers(size: size)
        let sink = Consumer()
        let path = try Passthrough(sink: sink, size: size)
        var count = 0
        func send() throws {
            count += 1
            path.process(try sample(pool, UInt32(count)))
            _ = try path.drain(count)
        }
        while path.timings.summary().outcomes[.poolFull] == nil && count < 7 { try send() }
        #expect(path.timings.summary().outcomes[.poolFull] == 1)
        for _ in 2..<SinkStall.limit { try send() }
        #expect(!path.stalled)
        try send()
        #expect(path.stalled && path.timings.summary().outcomes[.sinkFull] == nil)
        sink.release()
        try send()
        #expect(!path.stalled)
    }
}

extension LocalPipelineTests {
    @Test func deliveryBoundaries() {
        var windows = DeliveryWindows()
        windows.begin(at: 1)
        windows.receive(at: 60.999)
        #expect(windows.gap > 59)
        windows.receive(at: 61)
        #expect(windows.minimum == 1 && windows.windows == 1)
        windows.advance(to: 181)
        #expect(windows.minimum == 0 && windows.windows == 3)
        #expect(windows.gap == 120)
    }
}

extension LocalPipelineTests {
    @Test func stressSequence() throws {
        let pool = try LocalBuffers(size: .hd)
        let sample = try sample(pool, 1)
        let sink = LocalSink(checkPixels: false)
        let bypass = BypassSwitch()
        let stress = MeasurementStress(sink: sink, bypass: bypass)
        #expect(throws: LocalFailure.self) { try stress.verify([:]) }
        for prediction in 1...390 {
            stress.observe("generator")
            #expect(bypass.cause == (prediction == 390 ? .user : nil))
            if prediction == 360 { #expect(!stress.enqueue(sample)) }
        }
        #expect(stress.enqueue(sample))
        for cycle in 1...3 {
            if cycle > 1 {
                for _ in 1...19 {
                    stress.observe("generator")
                    #expect(bypass.cause == nil)
                }
                stress.observe("generator")
            }
            for _ in 1...30 {
                #expect(bypass.cause == .user)
                stress.observe("sink")
            }
            #expect(bypass.cause == nil)
        }
        for _ in 1...30 { stress.observe("generator") }
        var results: [FrameOutcome: Int] = [.bypassed: 90, .published: 456, .sinkFull: 1, .replaced: 2]
        try stress.verify(results)
        results[.renderFailed] = 1
        #expect(throws: LocalFailure.self) { try stress.verify(results) }
    }
}

extension LocalPipelineTests {
    @Test func restart() {
        var check = ProducerRecovery()
        for _ in 0..<20 { check.observe(neutral: true) }
        for _ in 0..<20 { check.observe(neutral: false) }
        for _ in 0..<14 { check.observe(neutral: true) }
        check.observe(neutral: false)
        #expect(check.periods == 1)
        for _ in 0..<15 { check.observe(neutral: true) }
        for _ in 0..<14 { check.observe(neutral: false) }
        #expect(!check.recovered)
        check.observe(neutral: false)
        #expect(check.recovered)
    }
}

extension LocalPipelineTests {
    @Test func queuedSuccessor() throws {
        let pool = try LocalBuffers(size: .hd)
        let sink = LocalSink()
        let path = try Passthrough(sink: sink)
        for id in 1...10 {
            path.processCapture(try sample(pool, UInt32(id)), newerQueued: id < 10)
        }
        let result = try path.drain(10)
        #expect(result.outcomes[.replaced] == 9)
        #expect(result.outcomes[.published] == 1)
        #expect(sink.snapshot.accepted == 1)
        #expect(sink.snapshot.last == CMTime(value: 10, timescale: 60000))
        #expect(sink.snapshot.invalid == 0)
    }
}

extension LocalPipelineTests {
    @Test func deliveryUnderGPUStall() throws {
        let sink = LocalSink(input: .fullHD)
        let profile = Timings { stage in
            if stage == "downscale" { Thread.sleep(forTimeInterval: 0.1) }
        }
        let path = try Passthrough(sink: sink, size: .fullHD, profile: profile)
        let input = SyntheticSource(size: .fullHD, seconds: 0.2)
        let count = try path.deliver(input, verifyDelivery: true)
        let result = try path.drain(count)
        #expect(count == 6)
        #expect(result.outcomes[.replaced] == nil)
        #expect(result.outcomes[.published] == count)
        #expect(sink.snapshot.accepted == count && sink.snapshot.invalid == 0)
    }
}

extension LocalPipelineTests {
    @Test func deliveryCountsActualSubmissions() throws {
        let sink = LocalSink()
        let path = try Passthrough(sink: sink)
        let input = SyntheticSource(size: .hd, seconds: 0.2, skipEvery: 2, missingColorEvery: 3)
        let count = try path.deliver(input, verifyDelivery: true)
        let result = try path.drain(count)
        #expect(count == 3)
        #expect(result.outcomes[.colorUnsupported] == 1)
        #expect(result.outcomes[.published] == 2)
        #expect(sink.snapshot.accepted == 2)
    }
}
