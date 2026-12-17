/// Require sustained live, neutral and live periods while one client stays connected.
struct ProducerRecovery {
    private(set) var periods = 0
    private var consecutive = 0
    var recovered: Bool { periods == 3 }

    mutating func observe(neutral: Bool) {
        guard !recovered else { return }
        consecutive = neutral == (periods == 1) ? consecutive + 1 : 0
        if consecutive == 15 {
            periods += 1
            consecutive = 0
        }
    }
}
