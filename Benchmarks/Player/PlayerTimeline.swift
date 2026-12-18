import CoreMedia
import Foundation

struct PlayerLabel: Sendable {
    struct Eye: Sendable {
        let right: Bool
        let box: CGRect
        let center: CGPoint?
        let radius: CGFloat
    }

    let eyes: [Eye]
    let blink: Int
    let opening: LidPair?
    let direction: String
    let gap: Bool

    init(row: [String: String]) throws {
        guard let id = Int(row["blink_id"] ?? ""), id >= 0,
            let horizontal = row["horizontal"], let vertical = row["vertical"],
            ["near", "unknown", "image_left", "image_right"].contains(horizontal),
            ["near", "unknown", "up", "down"].contains(vertical),
            ["True", "False"].contains(row["gap_before"] ?? "")
        else { throw LocalFailure("Invalid frame labels.") }
        blink = id
        opening = try Self.measurement(row)
        gap = row["gap_before"] == "True"
        direction = id > 0 ? "Blink \(id)" : "\(horizontal) / \(vertical)"
        eyes = try ["right_", "left_"].compactMap { key in
            try Self.eye(row, key: key)
        }
    }

    private static func measurement(_ row: [String: String]) throws -> LidPair? {
        guard row["face"] == "True", row["right_valid"] == "True", row["left_valid"] == "True",
            let right = row["right_opening_ratio"], let left = row["left_opening_ratio"],
            !right.isEmpty, !left.isEmpty
        else { return nil }
        guard let r = Double(right), let l = Double(left), r.isFinite, l.isFinite else {
            throw LocalFailure("Invalid eyelid measurement.")
        }
        return LidPair(r, l)
    }

    private static func eye(_ row: [String: String], key: String) throws -> Eye? {
        guard let valid = row[key + "valid"], let reliable = row[key + "iris_reliable"],
            ["True", "False"].contains(valid), ["True", "False"].contains(reliable),
            reliable == "False" || (valid == "True" && row["blink_id"] == "0")
        else { throw LocalFailure("Invalid eye mask.") }
        guard valid == "True" else { return nil }
        func value(_ suffix: String) throws -> Double {
            guard let number = Double(row[key + suffix] ?? ""), number.isFinite, abs(number) <= 16384
            else { throw LocalFailure("Invalid eye coordinate.") }
            return number
        }
        let x = try value("x0")
        let y = try value("y0")
        let box = try CGRect(x: x, y: y, width: value("x1") - x, height: value("y1") - y)
        guard box.size.width > 0, box.size.height > 0 else { throw LocalFailure("Invalid eye box.") }
        guard reliable == "True" else { return Eye(right: key == "right_", box: box, center: nil, radius: 0) }
        let center = try CGPoint(x: value("iris_x"), y: value("iris_y"))
        let radius = try value("iris_diameter_px") / 2
        guard radius > 0 else { throw LocalFailure("Invalid iris size.") }
        return Eye(right: key == "right_", box: box, center: center, radius: radius)
    }
}

struct PlayerTimeline: Sendable {
    let id = UUID()
    var displayPixels: [Int]?
    var audioDirectory: URL?
    var movieEnd: CMTime?
    let times: [CMTime]
    let labels: [PlayerLabel]
    let gaps: Set<Int>
    let blinks: [Int]
    private let declaredGaps: Set<Int>
    let hasOpenings: Bool
    let sessionID: UUID?
    var metadata: CameraMetadata?
    var targets: [PlayerVisit] = []
    var captureUsable = false
    var dropCount = 0
    let gapIndices: [Int]
    var calibratedCamera: NormalizationCamera?

    init(times: [CMTime], labels: [PlayerLabel] = [], gaps: Set<Int> = [], sessionID: UUID? = nil) throws {
        guard !times.isEmpty, times.allSatisfy(\.isNumeric),
            zip(times, times.dropFirst()).allSatisfy({ $0 <= $1 }),
            labels.isEmpty || labels.count == times.count
        else { throw LocalFailure("Invalid or empty video timeline.") }
        self.sessionID = sessionID
        self.times = times
        self.labels = labels
        hasOpenings = labels.contains { $0.opening != nil }
        var breaks = gaps.union(labels.indices.filter { labels[$0].gap })
        declaredGaps = breaks
        var history = [Double]()
        for i in times.indices.dropFirst() {
            let delta = (times[i] - times[i - 1]).seconds
            let sorted = history.sorted()
            let limit = sorted.isEmpty ? 0.1 : min(0.1, 1.6 * sorted[sorted.count / 2])
            if delta <= 0 || delta > limit + 1e-9 { breaks.insert(i) }
            if breaks.contains(i) {
                history.removeAll(keepingCapacity: true)
            } else {
                history.append(delta)
                if history.count > 15 { history.removeFirst() }
            }
        }
        self.gaps = breaks
        gapIndices = breaks.filter { times.indices.contains($0) }.sorted()
        blinks = labels.indices.filter { index in
            labels[index].blink > 0 && (index == 0 || labels[index - 1].blink != labels[index].blink)
        }
    }

    func elapsed(_ index: Int) -> Double { (times[index] - times[0]).seconds }

    func chartWindow(at index: Int) -> ClosedRange<Int> {
        let center = elapsed(index)
        func bound(_ seconds: Double, upper: Bool) -> Int {
            var low = 0
            var high = times.count
            while low < high {
                let mid = (low + high) / 2
                let time = elapsed(mid)
                if time < seconds || (upper && time == seconds) { low = mid + 1 } else { high = mid }
            }
            return low
        }
        return bound(center - 2, upper: false)...(bound(center + 2, upper: true) - 1)
    }

    func next(after index: Int, loop: ClosedRange<Int>?) -> Int? {
        if let loop, !loop.contains(index) || index == loop.upperBound { return loop.lowerBound }
        return index + 1 < times.count ? index + 1 : nil
    }

    /// An edit can remove the initial offset or a recorded gap. All other intervals must match.
    func checkSamples(_ samples: [CMTime]) throws {
        guard samples.count == times.count else { throw LocalFailure("Movie and label counts differ.") }
        for index in times.indices.dropFirst() {
            let recorded = times[index] - times[index - 1]
            let decoded = samples[index] - samples[index - 1]
            guard decoded > .zero, decoded == recorded || (declaredGaps.contains(index) && decoded < recorded)
            else { throw LocalFailure("Movie and labels disagree at frame \(index).") }
        }
    }

    /// The auxiliary writer uses numeric fields and fixed tokens without CSV quoting.
    static func labeled(_ url: URL, scale: Int32) throws -> Self {
        var header: [String] = []
        var labels: [PlayerLabel] = []
        var times: [CMTime] = []
        try RecordingLines.read(url) { bytes in
            try Task.checkCancellation()
            guard let line = String(data: bytes, encoding: .utf8) else { throw LocalFailure("Invalid label encoding.") }
            let fields = line.trimmingCharacters(in: .newlines)
                .components(separatedBy: ",")
            if header.isEmpty {
                guard Set(fields).count == fields.count else { throw LocalFailure("Duplicate columns.") }
                header = fields
                return
            }
            guard fields.count == header.count else { throw LocalFailure("Incomplete frame labels.") }
            let row = Dictionary(uniqueKeysWithValues: zip(header, fields))
            guard Int(row["frame"] ?? "") == times.count, let ticks = Int64(row["pts"] ?? ""),
                let seconds = Double(row["time_s"] ?? ""), abs(Double(ticks) / Double(scale) - seconds) < 0.000001
            else { throw LocalFailure("Frame or timestamp mismatch.") }
            let time = CMTime(value: ticks, timescale: scale)
            if let last = times.last, time <= last { throw LocalFailure("Duplicate or reversed timestamp.") }
            times.append(time)
            labels.append(try PlayerLabel(row: row))
        }
        return try Self(times: times, labels: labels)
    }
}
