import CoreMedia
import Foundation
import os

final class LocalSink: FrameSink {
    struct State {
        var accepted = 0
        var invalid = 0
        var last: CMTime?
        var delivery = DeliveryWindows()
    }
    private let input: CaptureSize
    private let checkCrop: Bool
    private let checkPixels: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())
    var snapshot: State { state.withLock { $0 } }

    init(input: CaptureSize = .hd, checkPixels: Bool = true, checkCrop: Bool = true) {
        self.input = input
        self.checkPixels = checkPixels
        self.checkCrop = checkCrop
    }

    func start() { state.withLock { $0.delivery.begin(at: hostSeconds()) } }

    func finish() -> State {
        state.withLock {
            $0.delivery.advance(to: hostSeconds())
            return $0
        }
    }

    func enqueue(_ sample: CMSampleBuffer) -> Bool {
        let time = sample.presentationTimeStamp
        let valid =
            time.isNumeric && sample.imageBuffer.map(CaptureSize.hd.accepts) == true
            && (!checkPixels || SyntheticSource.matches(sample, input: input, checkCrop: checkCrop))
        return state.withLock { value in
            guard valid, value.last.map({ $0 < time }) ?? true else {
                value.invalid += 1
                return false
            }
            let now = hostSeconds()
            value.delivery.receive(at: now)
            value.last = time
            value.accepted += 1
            return true
        }
    }
}

/// Count actual first deliveries on the host clock. Close empty intervals during stalls too.
struct DeliveryWindows {
    private var start: Double?
    private var previous: Double?
    private(set) var gap = 0.0
    private var current = 0
    private(set) var windows = 0
    private(set) var minimum: Int?

    mutating func begin(at now: Double) {
        start = now
        previous = now
    }

    mutating func advance(to now: Double) {
        guard let start, now.isFinite else { return }
        if let previous { gap = max(gap, now - previous) }
        while now >= start + Double(windows + 1) * 60 {
            minimum = min(minimum ?? current, current)
            current = 0
            windows += 1
        }
    }

    mutating func receive(at now: Double) {
        advance(to: now)
        previous = now
        current += 1
    }
}
