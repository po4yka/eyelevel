import Foundation

struct BlinkTrack: Sendable {
    typealias Input = BlinkDetector.Input

    let input: Input
    private(set) var readings = [BlinkReading]()
    private(set) var events = [BlinkEvent]()
    private var detector: BlinkDetector

    init(input: Input) {
        self.input = input
        detector = BlinkDetector(input: input)
    }

    mutating func append(_ pair: LidPair?, timeline: PlayerTimeline) {
        let index = readings.count
        let reading = detector.update(
            pair, index: index, time: timeline.elapsed(index),
            reset: timeline.blinkGaps.contains(index))
        readings.append(reading)
        if let event = reading.event { events.append(event) }
    }

    static func measured(_ timeline: PlayerTimeline) throws -> Self {
        guard !timeline.labels.isEmpty else { throw LocalFailure("No stored eyelid measurements.") }
        var result = Self(input: .measurements)
        for label in timeline.labels {
            try Task.checkCancellation()
            result.append(label.opening, timeline: timeline)
        }
        guard result.readings.contains(where: { $0.closure != nil })
        else { throw LocalFailure("No usable stored eyelid measurements. Use Vision.") }
        return result
    }

    func comparison(_ timeline: PlayerTimeline) -> BlinkComparison? {
        guard !timeline.labels.isEmpty else { return nil }
        let reference = timeline.blinks.map { first in
            var last = first
            while last + 1 < timeline.labels.count && timeline.labels[last + 1].blink == timeline.labels[first].blink {
                last += 1
            }
            return BlinkInterval(start: timeline.elapsed(first), end: timeline.elapsed(last))
        }
        let detected = events.map {
            BlinkInterval(start: timeline.elapsed($0.onset), end: timeline.elapsed($0.offset - 1))
        }
        return BlinkComparison(detected: detected, reference: reference)
    }
}

struct BlinkInterval: Sendable {
    let start: Double
    let end: Double
}

/// Both lists are chronological, disjoint intervals. Match the earliest compatible pair once.
struct BlinkComparison: Sendable {
    let matches: Int
    let extra: Int
    let missed: Int
    var precision: Double? { ratio(matches, matches + extra) }
    var recall: Double? { ratio(matches, matches + missed) }
    var f1: Double? { ratio(2 * matches, 2 * matches + extra + missed) }

    private func ratio(_ numerator: Int, _ denominator: Int) -> Double? {
        denominator == 0 ? nil : Double(numerator) / Double(denominator)
    }

    init(detected: [BlinkInterval], reference: [BlinkInterval]) {
        let tolerance = 0.0667
        var i = 0
        var j = 0
        var count = 0
        while i < detected.count && j < reference.count {
            let start = detected[i].start - reference[j].start
            let end = detected[i].end - reference[j].end
            if start < -tolerance || end < -tolerance {
                i += 1
            } else if start > tolerance || end > tolerance {
                j += 1
            } else {
                count += 1
                i += 1
                j += 1
            }
        }
        matches = count
        extra = detected.count - count
        missed = reference.count - count
    }
}

extension PlayerEngine {
    func scanBlinks(
        _ timeline: PlayerTimeline, input: BlinkTrack.Input,
        progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> BlinkTrack {
        if input == .measurements { return try BlinkTrack.measured(timeline) }
        var track = BlinkTrack(input: input)
        for index in timeline.times.indices {
            try Task.checkCancellation()
            let result = try await frame(index, mode: .vision)
            track.append(LidPair.measure(result.eyes), timeline: timeline)
            if index.isMultiple(of: 12) { await progress(index + 1) }
        }
        return track
    }
}
