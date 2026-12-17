import Foundation

enum BlinkCheck {
    static func run(_ arguments: [String]) -> Never {
        Task {
            do {
                let paths = arguments.filter { $0 != "--vision" && $0 != "--frames" }
                guard !paths.isEmpty else { throw LocalFailure("Supply a movie or recording.") }
                for path in paths {
                    let url = URL(fileURLWithPath: path)
                    let engine = PlayerEngine()
                    let timeline = try await engine.open(url)
                    let vision = arguments.contains("--vision") || !timeline.hasOpenings
                    let track = try await engine.scanBlinks(timeline, input: vision ? .vision : .measurements)
                    if arguments.contains("--frames") {
                        try export(track, timeline: timeline, url: url)
                    } else {
                        report(track, timeline: timeline)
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
        let input: String
        let reading: BlinkReading
    }

    private static func export(_ track: BlinkTrack, timeline: PlayerTimeline, url: URL) throws {
        let encoder = JSONEncoder()
        let name = timeline.sessionID?.uuidString ?? url.deletingPathExtension().lastPathComponent
        let camera = timeline.sessionID == nil ? "video" : (timeline.metadata?.mode.cameraKey ?? url.lastPathComponent)
        for (index, reading) in track.readings.enumerated() {
            let time = timeline.times[index]
            let row = Row(
                session: name, camera: camera, index: index, pts: time.value, scale: time.timescale,
                input: track.input.rawValue, reading: reading)
            var data = try encoder.encode(row)
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    private static func report(_ track: BlinkTrack, timeline: PlayerTimeline) {
        let valid = track.readings.count { $0.closure != nil }
        print(
            "\(track.input.rawValue): \(valid)/\(track.readings.count) closure estimates, \(track.events.count) blinks")
        if let score = track.comparison(timeline) {
            func number(_ value: Double?) -> String { value.map { String(format: "%.4f", $0) } ?? "n/a" }
            print(
                "Auxiliary agreement: matched \(score.matches), extra \(score.extra), missed \(score.missed), "
                    + "precision \(number(score.precision)), recall \(number(score.recall)), F1 \(number(score.f1))")
        }
    }
}
