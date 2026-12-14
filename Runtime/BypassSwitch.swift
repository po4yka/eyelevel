import os

/// The bypass state. The frame path reads it at each publication, and each thread can set it.
final class BypassSwitch: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isOn: Bool { state.withLock { $0 } }

    func set(_ isOn: Bool) {
        state.withLock { $0 = isOn }
    }
}
