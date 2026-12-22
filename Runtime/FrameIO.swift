import CoreMedia

/// Sources deliver on one serial queue. The callback must return without waiting for publication.
typealias FrameReceiver = @Sendable (CMSampleBuffer) -> Void

protocol FrameSink: Sendable {
    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool
}

/// The extension reads the sink continuously. When this many consecutive frames get no output buffer or no place in the sink, the sink has no reader.
struct SinkStall {
    static let limit = 60
    private var refused = 0
    var stalled: Bool { refused >= Self.limit }

    mutating func observe(accepted: Bool) {
        refused = accepted ? 0 : refused + 1
    }
}

/// Call beforeFrame with the number of prior submissions before taking a buffer.
/// Only offline verification can wait here. The frame receiver stays nonblocking.
protocol LocalFrameSource {
    func deliver(to receive: FrameReceiver, beforeFrame: (Int) throws -> Void) throws -> Int
}
