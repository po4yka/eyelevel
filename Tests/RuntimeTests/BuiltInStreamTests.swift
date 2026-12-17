import CoreMedia
import Testing

struct BuiltInStreamTests {
    @Test("Direct input requires native pixels and cannot replace system effects or recorder drop events")
    func selection() {
        let format = VirtualCamera.pixelFormat
        #expect(BuiltInStream.supports(builtIn: true, pixelFormat: format, needsDropCallbacks: false, effects: false))
        #expect(!BuiltInStream.supports(builtIn: false, pixelFormat: format, needsDropCallbacks: false, effects: false))
        #expect(!BuiltInStream.supports(builtIn: true, pixelFormat: 0, needsDropCallbacks: false, effects: false))
        #expect(!BuiltInStream.supports(builtIn: true, pixelFormat: format, needsDropCallbacks: true, effects: false))
        #expect(!BuiltInStream.supports(builtIn: true, pixelFormat: format, needsDropCallbacks: false, effects: true))
    }

    @Test("A rounded timestamp must agree with the independent host time")
    func clock() {
        let time = CMTime(value: 100_000, timescale: 100_000)
        #expect(BuiltInStream.matches(time, nanoseconds: 1_000_004_999))
        #expect(BuiltInStream.matches(time, nanoseconds: 999_995_001))
        #expect(!BuiltInStream.matches(time, nanoseconds: 1_000_011_000))
        #expect(!BuiltInStream.matches(CMTime(value: 1, timescale: 1), nanoseconds: 1_070_000_000))
        #expect(!BuiltInStream.matches(.invalid, nanoseconds: 1_000_000_000))
        #expect(!BuiltInStream.matches(.zero, nanoseconds: 0))
        #expect(!BuiltInStream.matches(time, nanoseconds: .nan))
        #expect(!BuiltInStream.matches(CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1), nanoseconds: 1e9))
    }

    @Test("Count internal gaps only, including gaps near the sequence number limit")
    func gaps() {
        var stream = InputContinuity()
        stream.observe(120)
        stream.observe(121)
        #expect(stream.missing == 0)
        stream.observe(125)
        stream.observe(128)
        #expect(stream.missing == 5)
        stream.observe(.max - 1)
        #expect(stream.missing == UInt64.max - 125)
    }

    @Test("An absent, duplicate or reversed sequence number invalidates the total for the run")
    func unavailable() {
        for number: UInt64 in [.max, 14, 12] {
            var stream = InputContinuity()
            stream.observe(14)
            stream.observe(number)
            stream.observe(18)
            #expect(stream.missing == nil)
        }
    }
}

extension BuiltInStreamTests {
    @Test func notifications() {
        var pending = QueueTiming.Pending()
        pending.insert(11, at: 1)
        pending.insert(12, at: 2)
        #expect(pending.take(12) == 2)
        #expect(pending.take(12) == nil)
        #expect(pending.take(11) == 1)
        for i in 0...128 { pending.insert(UInt(i), at: Double(i)) }
        #expect(pending.take(0) == nil)
        #expect(pending.take(128) == 128)
        #expect(pending.unused == 128)
    }

    @Test func queueDelay() {
        var readings = QueueReadings()
        readings.observe(depth: 3, pts: 1, notified: 1.0625, removed: 1.078125)
        readings.observe(depth: 2, pts: 1, notified: nil, removed: 2)
        readings.observe(depth: 1, pts: 1, notified: 3, removed: 2)
        #expect(readings.depth == 3)
        #expect(readings.backlog == 2)
        #expect(readings.unmatched == 2)
        #expect(readings.before.maximum == 0.0625)
        #expect(readings.wait.maximum == 0.015625)
        #expect(readings.wait.count == 1)
        #expect(readings.wait.report.hasPrefix("15.62 /"))
    }
}
