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
