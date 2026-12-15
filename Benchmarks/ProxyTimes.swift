/// Durations in seconds for one frame in the system path.
struct ProxyTimes {
    let copies: Double
    let estimator: Double
    let generator: Double
    let validation: Double
}

/// The last prediction ends before the host checks the output tensors.
struct ProxyTiming {
    let completed: Double
    let validated: Double

    var validation: Double { validated - completed }

    func late(deadline: Double) -> Bool { completed > deadline }

    func copies(inputSeconds: Double, outputFinished: Double) -> Double {
        inputSeconds + (outputFinished - validated)
    }
}
