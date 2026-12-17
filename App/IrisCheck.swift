import Foundation

enum IrisCheck {
    static func run(_ arguments: [String]) -> Never {
        Task {
            do {
                if arguments == ["--patches"] {
                    try patches()
                } else {
                    let paths = arguments.filter { $0 != "--frames" && $0 != "--sample" }
                    guard !paths.isEmpty else { throw LocalFailure("Supply a movie or recording.") }
                    for path in paths {
                        try await scan(
                            URL(fileURLWithPath: path), frames: arguments.contains("--frames"),
                            sample: arguments.contains("--sample"))
                    }
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        dispatchMain()
    }

    private struct Row: Encodable {
        let version = 2
        let session: String
        let camera: String
        let index: Int
        let pts: Int64
        let scale: Int32
        let irises: IrisFrame
    }

    private static func write(_ value: some Encodable) throws {
        var output = try JSONEncoder().encode(value)
        output.append(10)
        try FileHandle.standardOutput.write(contentsOf: output)
    }

    private static func scan(_ url: URL, frames: Bool, sample: Bool) async throws {
        let engine = PlayerEngine()
        let timeline = try await engine.open(url)
        let session = timeline.sessionID?.uuidString ?? url.deletingPathExtension().lastPathComponent
        let camera = timeline.sessionID == nil ? "video" : (timeline.metadata?.mode.cameraKey ?? url.lastPathComponent)
        var stats = IrisStatistics()
        let count = timeline.times.count
        let starts = (0...4).map { max(0, count - 12) * $0 / 4 }
        for i in timeline.times.indices {
            if sample && !starts.contains(where: { i >= $0 && i < $0 + 12 }) { continue }
            guard let result = try await engine.frame(i, mode: .irises).irises else {
                throw LocalFailure("Missing iris result.")
            }
            if frames {
                let time = timeline.times[i]
                try write(
                    Row(
                        session: session, camera: camera, index: i, pts: time.value,
                        scale: time.timescale, irises: result))
            } else {
                stats.append(result, label: timeline.labels.isEmpty ? nil : timeline.labels[i])
            }
        }
        if !frames { print(stats.summary) }
    }

    /// One synchronous request and response. Do not queue images from Training.
    private static func patches() throws {
        var tracker = IrisTracking(input: .measurements)
        var index = 0
        let size = 96 * 64
        let length = 17 + size * 2
        let input = FileHandle.standardInput
        while true {
            var data = Data()
            while data.count < length {
                guard let part = try input.read(upToCount: length - data.count), !part.isEmpty else {
                    if data.isEmpty { return }
                    throw LocalFailure("Truncated eye patch.")
                }
                data.append(part)
            }
            let time = data.withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
            guard time.isFinite, data[16] <= 1 else { throw LocalFailure("Invalid patch header.") }
            func patch(_ side: Int) -> IrisPatch? {
                let opening = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8 + side * 4, as: Float.self) }
                guard opening.isFinite, (0...1).contains(opening) else { return nil }
                let start = 17 + size * side
                return IrisPatch(pixels: Array(data[start..<(start + size)]), opening: Double(opening))
            }
            try write(tracker.update(right: patch(0), left: patch(1), index: index, time: time, reset: data[16] == 1))
            index += 1
        }
    }
}

private struct IrisStatistics {
    var total = 0
    var visible = 0
    var reference = 0
    var errors = [Double]()

    mutating func append(_ frame: IrisFrame, label: PlayerLabel?) {
        for (right, mark) in [(true, frame.right), (false, frame.left)] {
            total += 1
            if mark.center != nil { visible += 1 }
            guard let eye = label?.eyes.first(where: { $0.right == right }), let target = eye.center else { continue }
            reference += 1
            if let p = mark.center { errors.append(hypot(p.x - target.x, p.y - target.y) / (2 * eye.radius)) }
        }
    }

    var summary: String {
        let prefix = "Visible eyes \(visible)/\(total), auxiliary matches \(errors.count)/\(reference)"
        guard !errors.isEmpty else { return prefix + ", error n/a" }
        let sorted = errors.sorted()
        func percentile(_ fraction: Double) -> Double {
            let position = fraction * Double(sorted.count - 1)
            let i = Int(position)
            return sorted[i] + (position - Double(i)) * (sorted[Int(ceil(position))] - sorted[i])
        }
        return prefix
            + String(
                format: ", center error in iris diameters p50 %.4f p90 %.4f",
                percentile(0.5), percentile(0.9))
    }
}
