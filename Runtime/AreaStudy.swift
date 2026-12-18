import Foundation

/// All sessions in a study use one ordered layout and one eye.
struct AreaStudy: Encodable, Sendable {
    struct Input: Sendable {
        let session, day, scenario, fit: String
        let samples: [GazeTrace.Sample]
        let events: [GazeEvent]
    }

    struct Interval: Encodable, Sendable {
        var seconds: [Double]
        var observed: Double { seconds.reduce(0, +) }

        func share(_ index: Int) -> Double? {
            let total = observed
            return total > 0 ? seconds[index] / total : nil
        }
    }

    struct Result: Encodable, Sendable {
        let session, day, scenario, fit: String
        let duration: Double
        let missing, offscreen: Int
        let distribution: GazeDistribution
        let intervals: [Interval]

        init(_ input: Input, areas: [GazeArea], eye: GazeTrace.Eye, bins: Int) {
            session = input.session
            day = input.day
            scenario = input.scenario
            fit = input.fit
            let start = input.samples.first?.time ?? 0
            duration = (input.samples.last?.time ?? start) - start
            let trace = GazeTrace(input.samples[...], eye: eye)
            missing = trace.missing
            offscreen = trace.offscreen
            distribution = GazeDistribution(trace, areas: areas, start: start, events: input.events)
            intervals = Self.timeline(trace, areas: areas, bins: bins, start: start, duration: duration)
        }

        // Split the two half-intervals at bin edges. A gap contributes no time.
        private static func timeline(_ trace: GazeTrace, areas: [GazeArea], bins: Int, start: Double, duration: Double)
            -> [Interval]
        {
            var values = Array(repeating: Interval(seconds: Array(repeating: 0, count: areas.count + 1)), count: bins)
            guard duration > 0 else { return values }
            var bin = 0
            func add(_ low: Double, _ high: Double, _ area: Int) {
                var cursor = low
                while cursor < high {
                    let edge = bin == bins - 1 ? duration : duration * (Double(bin + 1) / Double(bins))
                    let end = min(high, edge)
                    values[bin].seconds[area] += max(0, end - cursor)
                    if high <= edge || bin == bins - 1 { break }
                    bin += 1
                    cursor = max(cursor, edge)
                }
            }
            var previous = 0.0
            var region = 0
            for point in trace.vertices {
                let time = point.time - start
                let next = areas.firstIndex { $0.contains(point.point) } ?? areas.count
                if point.connected {
                    let middle = previous + (time - previous) / 2
                    add(previous, middle, region)
                    add(middle, time, next)
                }
                region = next
                previous = time
            }
            return values
        }
    }

    enum Metric: String, CaseIterable {
        case share = "Share (%)"
        case dwell = "Dwell (s)"
        case visits = "Visits"
        case first = "First visit (s)"
        case fixations = "Fixations"
        case fixed = "Fixation time (s)"

        func delta(_ a: Result, _ b: Result, at index: Int) -> Double? {
            guard let x = value(a, at: index), let y = value(b, at: index) else { return nil }
            return y - x
        }

        func value(_ result: Result, at index: Int) -> Double? {
            guard result.distribution.total > 0 else { return nil }
            let row = result.distribution.rows[index]
            switch self {
            case .share: return row.share * 100
            case .dwell: return row.seconds
            case .visits: return Double(row.visits)
            case .first: return row.first
            case .fixations: return Double(row.fixations)
            case .fixed: return row.fixedSeconds
            }
        }
    }

    struct Export: Encodable {
        let study: AreaStudy
        let baseline: String
        let comparison: String?
        let differences: [String: [Double?]]
    }

    func export(first: Int, second: Int) -> Export {
        let a = sessions[first]
        let b = sessions[second]
        var differences = [String: [Double?]]()
        if first != second {
            for metric in Metric.allCases {
                let key = metric == .share ? "Share (pp)" : metric.rawValue
                differences[key] = a.distribution.rows.indices.map { metric.delta(a, b, at: $0) }
            }
        }
        return Export(
            study: self, baseline: a.session, comparison: first == second ? nil : b.session, differences: differences)
    }

    let areas: [GazeArea]
    let display: [Int]
    let eye: String
    let bins: Int
    let sessions: [Result]

    @concurrent static func analyze(_ inputs: [Input], areas: [GazeArea], display: [Int], eye: GazeTrace.Eye, bins: Int)
        async throws -> Self
    {
        guard (1...20).contains(bins), !areas.isEmpty, Set(inputs.map(\.session)).count == inputs.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var results = [Result]()
        for input in inputs.sorted(by: { ($0.day, $0.session) < ($1.day, $1.session) }) {
            try Task.checkCancellation()
            results.append(Result(input, areas: areas, eye: eye, bins: bins))
        }
        return Self(areas: areas, display: display, eye: eye.rawValue, bins: bins, sessions: results)
    }
}
