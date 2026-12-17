import CoreMedia

/// Sources deliver on one serial queue. The callback must return without waiting for publication.
typealias FrameReceiver = @Sendable (CMSampleBuffer) -> Void

protocol FrameSink: Sendable {
    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool
}

/// The extension reads the sink continuously, so a sink that refuses this many consecutive frames has no reader.
struct SinkStall {
    static let limit = 60
    private var refused = 0
    var stalled: Bool { refused >= Self.limit }

    mutating func observe(accepted: Bool) {
        refused = accepted ? 0 : refused + 1
    }
}

protocol LocalFrameSource {
    func deliver(to receive: FrameReceiver) throws -> Int
}
