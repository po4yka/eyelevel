import CoreGraphics
import Foundation

struct DetectorReference: Sendable {
    let labelCount: Int
    let pupilCount: Int
    let irisCount: Int
    let pupilMedian: Double?
    let irisMedian: Double?

    init(_ rows: [(DetectorEye, CGPoint)]) {
        let pupil = rows.compactMap { eye, target in eye.pupil.map { Double(hypot($0.x - target.x, $0.y - target.y)) } }
        let iris = rows.compactMap { eye, target in eye.iris.map { Double(hypot($0.x - target.x, $0.y - target.y)) } }
        labelCount = rows.count
        pupilCount = pupil.count
        irisCount = iris.count
        pupilMedian = FrameStatistics.percentile(pupil, 0.5)
        irisMedian = FrameStatistics.percentile(iris, 0.5)
    }
}

struct DetectorStats: Sendable {
    var reference: DetectorReference?
    var first = 0
    var second = 0
    var paired = 0
    var seeds = 0
    var median: Double?
    var p95: Double?
    var worst: Int?
    var missing: Int? { losses.first }
    var losses = [Int]()

    init(_ samples: [DetectorSample], pair: DetectorPair, right: Bool, labels: [PlayerLabel]) {
        if pair == .iris && !labels.isEmpty {
            reference = DetectorReference(
                samples.compactMap { sample in
                    guard let target = labels[sample.index].eyes.first(where: { $0.right == right })?.center else {
                        return nil
                    }
                    return (right ? sample.right : sample.left, target)
                })
        }
        var distances = [Double]()
        var unavailable = false
        var peak = -Double.infinity
        for sample in samples {
            let eye = right ? sample.right : sample.left
            let (a, b) = eye.positions(pair)
            if a != nil { first += 1 }
            if b != nil { second += 1 }
            if pair == .anchors && sample.initialized {
                unavailable = false
                seeds += 1
                continue
            }
            guard let d = eye.distance(pair) else {
                if !unavailable { losses.append(sample.index) }
                unavailable = true
                continue
            }
            unavailable = false
            distances.append(d)
            if d > peak {
                peak = d
                worst = sample.index
            }
        }
        paired = distances.count
        median = FrameStatistics.percentile(distances, 0.5)
        p95 = FrameStatistics.percentile(distances, 0.95)
    }
}

struct DetectorScan: Sendable {
    let range: ClosedRange<Int>
    private let samples: [DetectorSample]
    private let events: [DetectorPair: [Int]]
    private let stats: [DetectorPair: [DetectorStats]]

    init(range: ClosedRange<Int>, samples: [DetectorSample], labels: [PlayerLabel] = []) {
        self.range = range
        self.samples = samples
        let rows = Dictionary(
            uniqueKeysWithValues: DetectorPair.allCases.map { pair in
                (pair, [true, false].map { DetectorStats(samples, pair: pair, right: $0, labels: labels) })
            })
        stats = rows
        events = rows.mapValues { Set($0.flatMap(\.losses)).sorted() }
    }

    func losses(_ pair: DetectorPair) -> [Int] { events[pair] ?? [] }

    func sample(at index: Int) -> DetectorSample? {
        guard range.contains(index) else { return nil }
        return samples[index - range.lowerBound]
    }

    func results(_ pair: DetectorPair) -> [DetectorStats] { stats[pair] ?? [] }
}

extension PlayerEngine {
    func scanDetectors(_ timeline: PlayerTimeline, range: ClosedRange<Int>, progress: @Sendable (Int) async -> Void)
        async throws -> DetectorScan
    {
        guard range.lowerBound >= 0, range.upperBound < timeline.times.count else {
            throw LocalFailure("Invalid comparison range.")
        }
        await resetComparison()
        var samples = [DetectorSample]()
        do {
            for index in range {
                try Task.checkCancellation()
                let frame = try await frame(index, mode: .detectors)
                guard let sample = frame.comparison else { throw LocalFailure("Missing detector results.") }
                samples.append(sample)
                await progress(samples.count)
            }
            try Task.checkCancellation()
        } catch {
            await resetComparison()
            throw error
        }
        await resetComparison()
        return DetectorScan(range: range, samples: samples, labels: timeline.labels)
    }
}
