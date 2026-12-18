import Foundation

struct AccuracyReport: Decodable, Identifiable, Sendable {
    typealias Eye = GazeTrace.Eye

    enum Metric: String, CaseIterable {
        case direction = "Direction"
        case screen = "Screen"
        case horizontal = "Horizontal"
        case vertical = "Vertical"
        case coverage = "Coverage"

        var unit: String {
            switch self {
            case .screen: "px"
            case .coverage: "%"
            default: "°"
            }
        }

        func format(_ value: Double?) -> String {
            guard let value else { return "Not measured" }
            return String(format: self == .coverage ? "%.1f" : "%.2f", value) + unit
        }
    }

    struct Stats: Decodable {
        let median, p95: Double
        var valid: Bool { median >= 0 && p95 >= median && p95.isFinite }
    }

    struct Jitter: Decodable {
        let fixations: Int
        let horizontal, vertical: Stats?
    }

    struct Result: Decodable {
        let frames: Int
        let screenPx, directionDeg, horizontalDeg, verticalDeg: Stats?
        let verticalUpDeg, verticalDownDeg: Stats?
        let biasPx: [Double]?
        let jitterPx, jitterDeg: Jitter?
        let diagnostic: [String: String]?

        func stats(_ metric: Metric) -> Stats? {
            switch metric {
            case .direction: directionDeg
            case .horizontal: horizontalDeg
            case .vertical: verticalDeg
            case .screen: screenPx
            case .coverage: nil
            }
        }

        func valid(_ eligible: Int, angular: Bool) -> Bool {
            guard (0...eligible).contains(frames) else { return false }
            let angles = [directionDeg, horizontalDeg, verticalDeg, verticalUpDeg, verticalDownDeg].compactMap { $0 }
            guard angular || (angles.isEmpty && jitterDeg == nil) else { return false }
            guard angles.allSatisfy({ $0.valid && $0.p95 <= 180 }), screenPx?.valid != false else { return false }
            if frames == 0 && (!angles.isEmpty || screenPx != nil || biasPx != nil) { return false }
            if let biasPx, biasPx.count != 2 || !biasPx.allSatisfy(\.isFinite) { return false }
            return [jitterPx, jitterDeg].compactMap { $0 }.allSatisfy { jitter in
                (0...frames / 2).contains(jitter.fixations) && jitter.horizontal?.valid != false
                    && jitter.vertical?.valid != false
            }
        }
    }

    struct Group: Decodable {
        let target: [Double]?
        let eligibleFrames: Int
        let binocular, right, left: Result

        func score(_ eye: Eye) -> Result {
            switch eye {
            case .binocular: binocular
            case .right: right
            case .left: left
            }
        }

        func value(_ eye: Eye, _ metric: Metric, p95: Bool) -> Double? {
            let result = score(eye)
            if metric == .coverage {
                return eligibleFrames > 0 ? 100 * Double(result.frames) / Double(eligibleFrames) : nil
            }
            let values = result.stats(metric)
            return p95 ? values?.p95 : values?.median
        }

        func valid(angular: Bool) -> Bool {
            guard eligibleFrames >= 0, eligibleFrames <= Int(Int32.max),
                [left, right, binocular].allSatisfy({ $0.valid(eligibleFrames, angular: angular) })
            else { return false }
            return binocular.frames <= min(right.frames, left.frames)
                && right.frames - binocular.frames <= eligibleFrames - left.frames
        }

        func estimate(_ eye: Eye, display: [Int]) -> CGPoint? {
            guard eye != .binocular, let target, let bias = score(eye).biasPx else { return nil }
            return CGPoint(x: target[0] + bias[0] / Double(display[0]), y: target[1] + bias[1] / Double(display[1]))
        }
    }

    struct Fixation: Decodable {
        let index: Int
        let target: [Double]
        let pose: String
        let binocular: Result
    }

    struct Session: Decodable {
        let session, day, scenario: String
        let split, position, lighting: String?
        let placement: CameraPlacement?
        let distanceMm: Double?
        let measuredLight: AccuracyLight?
        let overall: Group
        let targets: [Group]
        let poses: [String: Group]
        let fixations: [Fixation]
        let gazeEvents: EventLog?

        func ranked(_ eye: Eye, _ metric: Metric, p95: Bool) -> [Int] {
            let values = targets.map { $0.value(eye, metric, p95: p95) }
            return targets.indices.sorted { a, b in
                guard let x = values[a] else { return false }
                guard let y = values[b] else { return true }
                return metric == .coverage ? x < y : x > y
            }
        }

        func valid(angular: Bool) -> Bool {
            guard gazeEvents?.valid != false, !session.isEmpty, !day.isEmpty, overall.valid(angular: angular),
                targets.allSatisfy({ $0.valid(angular: angular) && $0.eligibleFrames > 0 }),
                poses.values.allSatisfy({ $0.valid(angular: angular) }),
                overall.matches(targets), overall.matches(Array(poses.values))
            else { return false }
            var points = Set<[Double]>()
            for item in targets {
                guard let point = item.target, point.count == 2, point.allSatisfy({ (0...1).contains($0) }),
                    points.insert(point).inserted
                else { return false }
            }
            var indices = Set<Int>()
            var byPoint = [[Double]: Int]()
            var byPose = [String: Int]()
            for item in fixations {
                guard item.index >= 0, indices.insert(item.index).inserted, points.contains(item.target),
                    poses[item.pose] != nil, item.binocular.valid(overall.eligibleFrames, angular: angular)
                else { return false }
                byPoint[item.target, default: 0] += item.binocular.frames
                byPose[item.pose, default: 0] += item.binocular.frames
            }
            return targets.allSatisfy { byPoint[$0.target ?? []] == $0.binocular.frames }
                && poses.allSatisfy { byPose[$0.key] == $0.value.binocular.frames }
        }
    }

    let id = UUID()
    struct Stabilization: Decodable {
        let mode: GazeStabilizer.Mode
        let pooled: Group
    }
    let stabilization: Stabilization?
    let fixedBaseline: Group?
    let pooled: Group
    let instrument: Bool
    let method, comparisonKey, screenArrangement: String?
    let camera: String?
    let displayPixels: [Int]?
    let geometryMm: [Double]?
    let sessions: [Session]?
    let fit: Fit?

    struct Fit: Decodable {
        let day, session: String
        let split, position, lighting, scenario: String?
        let placement: CameraPlacement?
        let distanceMm: Double?
    }

    enum CodingKeys: CodingKey {
        case pooled, method, comparisonKey, screenArrangement, camera, stabilization, fixedBaseline, instrument,
            displayPixels, geometryMm,
            sessions, fit
    }

    func validate() throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        if let geometryMm {
            guard geometryMm.count == 6, geometryMm.allSatisfy(\.isFinite),
                [0, 1, 2, 5].allSatisfy({ geometryMm[$0] > 0 })
            else { throw invalid }
        }
        let angular = geometryMm != nil
        guard pooled.valid(angular: angular) else { throw invalid }
        if let stabilization {
            let filtered = stabilization.pooled
            guard !instrument, sessions != nil, stabilization.mode != .off,
                filtered.valid(angular: angular), pooled.matches([filtered])
            else { throw invalid }
        }
        if let fixedBaseline {
            guard !instrument, sessions != nil, fixedBaseline.valid(angular: angular), pooled.matches([fixedBaseline])
            else { throw invalid }
        }
        guard let sessions else {
            guard displayPixels == nil, fit == nil else { throw invalid }
            return
        }
        try validateConditions(sessions)
        guard let displayPixels, displayPixels.count == 2, displayPixels.allSatisfy({ (1...65536).contains($0) }),
            !sessions.isEmpty, let fit, !fit.day.isEmpty, !fit.session.isEmpty,
            Set(sessions.map(\.session)).count == sessions.count,
            !instrument || sessions.allSatisfy({ $0.gazeEvents == nil }),
            sessions.allSatisfy({ $0.day != fit.day && $0.session != fit.session && $0.valid(angular: angular) }),
            pooled.matches(sessions.map(\.overall))
        else { throw invalid }
    }
}

extension AccuracyReport.Group {
    func matches(_ parts: [Self]) -> Bool {
        eligibleFrames == parts.reduce(0) { $0 + $1.eligibleFrames }
            && AccuracyReport.Eye.allCases.allSatisfy { eye in
                score(eye).frames == parts.reduce(0) { $0 + $1.score(eye).frames }
            }
    }
}

extension AccuracyReport {
    struct EventLog: Decodable, Sendable {
        let frames, paired: Int
        let duration: Double
        let items: [GazeEvent]
        let trace: [GazeTrace.Sample]?

        var valid: Bool {
            guard frames >= 0, (0...frames).contains(paired), duration.isFinite, duration >= 0,
                items.count <= paired, frames > 1 ? duration > 0 : duration == 0
            else { return false }
            if let trace, !GazeTrace.valid(trace, frames: frames, paired: paired, duration: duration) { return false }
            var previous: GazeEvent?
            var used = 0
            for event in items {
                guard event.valid, event.last < frames, event.end <= duration,
                    event.start >= (previous?.end ?? 0), event.first >= (previous?.last ?? 0)
                else { return false }
                if let trace {
                    guard trace[event.first].time == event.start, trace[event.last].time == event.end,
                        trace[event.first...event.last].allSatisfy({ $0.right != nil && $0.left != nil })
                    else { return false }
                }
                let count = event.last - event.first + 1
                guard event.kind == .fixation ? count >= 4 : event.last < frames - 1,
                    count <= paired, used <= paired - count + (previous?.last == event.first ? 1 : 0)
                else { return false }
                used += count - (previous?.last == event.first ? 1 : 0)
                previous = event
            }
            return true
        }
    }
}

extension AccuracyReport {
    var studyInputs: [AreaStudy.Input] {
        guard !instrument, let fit else { return [] }
        return (sessions ?? []).compactMap { session in
            guard let log = session.gazeEvents, let trace = log.trace, trace.count >= 2 else { return nil }
            return AreaStudy.Input(
                session: session.session, day: session.day, scenario: session.scenario,
                fit: fit.session, samples: trace, events: log.items)
        }
    }

    func additionalInputs(from report: AccuracyReport) -> [AreaStudy.Input] {
        guard displayPixels == report.displayPixels else { return [] }
        let existing = Set(studyInputs.map(\.session))
        return report.studyInputs.filter { !existing.contains($0.session) }
    }
}
