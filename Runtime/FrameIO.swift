import CoreMedia

/// Sources deliver on one serial queue. The callback must return without waiting for publication.
typealias FrameReceiver = @Sendable (CMSampleBuffer) -> Void

protocol FrameSink: Sendable {
    func enqueue(_ sampleBuffer: CMSampleBuffer) -> Bool
}

protocol LocalFrameSource {
    func deliver(to receive: FrameReceiver) throws -> Int
}
