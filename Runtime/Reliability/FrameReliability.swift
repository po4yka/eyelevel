import Foundation

struct ReliabilityReport: Encodable, Sendable {
    enum Verdict: String, Encodable { case reliable, review, unreliable }
    enum Issue: String, Encodable {
        case darkScene, brightScene, flatScene
        case trackingLoss, multipleFaces, disagreement, invalidCrop, invalidEye
        case gap, acquiring, recovery, weakFlow, offset, drift, keyframe, noLandmarks
        case asymmetric, prolonged, eyeUncertain, blinkBaseline
    }

    var verdict = Verdict.reliable
    var faults = [Issue]()
    var warnings = [Issue]()
    var right: EyeReliability?
    var left: EyeReliability?
    var blink = BlinkPhase.unavailable
    var disagreement: Double?
    var coverage: Double?
    var faces: Int?

    mutating func inspect(_ track: TrackingReport) {
        switch track.phase {
        case .lost: faults.append(.trackingLoss)
        case .acquired, .reacquired: warnings.append(.acquiring)
        case .keyframe: warnings.append(.keyframe)
        case .tracked, .corrected: break
        }
        if let support = track.support, support < 7 || (track.quality ?? 0) < 0.36 {
            warnings.append(.weakFlow)
        }
        if (track.offset ?? 0) > 7 { warnings.append(.offset) }
        if (track.drift ?? 0) > 0.065 { warnings.append(.drift) }
    }

    mutating func inspect(_ observation: FrameReliability.Observation, previous: ReliabilityReport?) {
        coverage = observation.coverage
        faces = observation.faces
        blink = observation.irises?.phase ?? .unavailable
        disagreement = observation.disagreement
        if (observation.faces ?? 0) > 1 { faults.append(.multipleFaces) }
        if let disagreement {
            if disagreement >= 0.12 {
                faults.append(.disagreement)
            } else if disagreement > 0.075 && !warnings.contains(.drift) {
                warnings.append(.drift)
            }
        } else if observation.faces != nil {
            warnings.append(.noLandmarks)
        }
        if observation.coverage < 0.95 { warnings.append(.invalidCrop) }
        inspectLids(observation)
        inspectEyes(observation, previous: previous)
    }

    private mutating func inspectLids(_ observation: FrameReliability.Observation) {
        if blink == .asymmetric { warnings.append(.asymmetric) }
        if blink == .prolonged { warnings.append(.prolonged) }
        if observation.irises != nil, blink == .acquiring || blink == .unavailable { warnings.append(.blinkBaseline) }
    }

    private mutating func inspectEyes(_ observation: FrameReliability.Observation, previous: ReliabilityReport?) {
        var r = EyeReliability(
            signal: observation.right, reading: observation.irises?.right.reading,
            previous: previous?.right?.signal)
        var l = EyeReliability(
            signal: observation.left, reading: observation.irises?.left.reading,
            previous: previous?.left?.signal)
        if let pair = observation.irises, pair.conflictingFits {
            r.flagConflict()
            l.flagConflict()
        }
        if previous?.blink == .reopening {
            r.flagSettling()
            l.flagSettling()
        }
        right = r
        left = l
        if !r.faults.isEmpty || !l.faults.isEmpty { faults.append(.invalidEye) }
        if !r.warnings.isEmpty || !l.warnings.isEmpty { warnings.append(.eyeUncertain) }
    }
}

/// Keep only the last measurement and a bounded count of clean observations.
struct FrameReliability {
    struct Observation {
        let right: EyeSignal?
        let left: EyeSignal?
        let irises: IrisFrame?
        let faces: Int?
        let disagreement: Double?
        let coverage: Double
    }

    private var previous: ReliabilityReport?
    private var clean = 0
    private var recovering = false

    mutating func assess(_ track: TrackingReport, observation: Observation?, gap: Bool) -> ReliabilityReport {
        if gap || track.phase == .acquired || track.phase == .reacquired { self = Self() }
        var report = ReliabilityReport()
        report.inspect(track)
        if gap { report.warnings.append(.gap) }
        if let observation, track.phase != .lost {
            report.inspect(observation, previous: previous)
        } else if track.phase != .lost {
            report.faults.append(.invalidCrop)
        }
        if !report.faults.isEmpty {
            recovering = true
            clean = 0
            previous = nil
            report.verdict = .unreliable
            return report
        }
        if track.phase == .acquired || track.phase == .reacquired || gap { recovering = true }
        if recovering {
            clean = report.warnings.isEmpty ? clean + 1 : 0
            recovering = clean < 2
            if recovering && report.warnings.isEmpty { report.warnings.append(.recovery) }
        }
        if !report.warnings.isEmpty { report.verdict = .review }
        previous = report
        return report
    }
}

extension IrisFrame {
    /// Coordinates use the same 64-pixel eye width on both sides.
    var conflictingFits: Bool {
        if phase == .reopening { return true }
        guard let a = right.reading.fit, let b = left.reading.fit else { return false }
        if let widthA = right.region?.width, let widthB = left.region?.width,
            let radiusA = right.radius, let radiusB = left.radius,
            max(widthA, widthB) > 1.08 * min(widthA, widthB),
            max(radiusA, radiusB) > 1.15 * min(radiusA, radiusB)
        {
            return true
        }
        let scale = min(a.radius, b.radius)
        return abs(a.x - b.x) > 0.75 * scale || abs(a.y - b.y) > 0.4 * scale
            || abs(a.radius - b.radius) > 0.35 * scale
    }
}
