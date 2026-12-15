import os

/// Why the host publishes the source frame without correction.
enum BypassCause: Sendable {
    /// The switch in the window or the bypass shortcut (REQ-14).
    case user
    /// Center Stage is active on the camera: it changes the camera geometry (REQ-18).
    case centerStage
}

/// The bypass state. The window and the camera callbacks write it, and the frame path reads it.
final class BypassSwitch: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: Set<BypassCause>())

    /// Center Stage is first: with it the frame is not applicable for correction, so the frame is not a bypass of the user in the report.
    var cause: BypassCause? {
        withCause { $0 }
    }

    /// Hold the switch from the final buffer selection until the sink accepts or rejects the sample.
    func withCause<Result>(_ publish: (BypassCause?) -> Result) -> Result {
        state.withLockUnchecked { publish($0.contains(.centerStage) ? .centerStage : $0.first) }
    }

    func set(_ cause: BypassCause, _ isOn: Bool) {
        state.withLock { if isOn { $0.insert(cause) } else { $0.remove(cause) } }
    }
}
