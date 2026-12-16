import Foundation
import simd

/// Report numeric diagnostics only. Keep missing detections in the denominator.
enum NormalizationCheck {
    static func run(_ arguments: [String]) -> Never {
        Task {
            do {
                var paths = arguments[...]
                var options = NormalizationOptions()
                if paths.first == "--profile", paths.count > 1 {
                    paths.removeFirst()
                    options.profile = URL(fileURLWithPath: paths.removeFirst())
                }
                let all = paths.first == "--all"
                if all { paths.removeFirst() }
                guard !paths.isEmpty else { throw LocalFailure("Supply a movie or recording.") }
                for path in paths {
                    try await check(URL(fileURLWithPath: path), options: options, all: all)
                }
                exit(0)
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func check(_ url: URL, options: NormalizationOptions, all: Bool) async throws {
        let engine = PlayerEngine()
        let timeline = try await engine.open(url)
        let count = timeline.times.count
        var selected = Set([0, count / 2, count - 1])
        selected.formUnion(timeline.blinks.prefix(2))
        selected.formUnion(timeline.gaps.filter { $0 < count }.sorted().prefix(2))
        let indices = all ? Array(0..<count) : Set(selected.flatMap { $0..<min(count, $0 + 4) }).sorted()
        for mode in [PlayerMode.eyes, .face] {
            var stats = Statistics()
            for index in indices {
                let frame = try await engine.frame(index, mode: mode, settings: options)
                try stats.add(frame)
            }
            print("\(mode.rawValue): \(stats.summary)")
            guard stats.valid > 0 else { throw LocalFailure("No usable face.") }
        }
    }

    private struct Statistics {
        var total = 0
        var valid = 0
        var coverage = 1.0
        var residual = 0.0
        var roundTrip = 0.0

        mutating func add(_ frame: PlayerFrame) throws {
            total += 1
            guard let report = frame.alignment else { return }
            let warp = report.warp
            guard frame.output?.width == warp.region.width, frame.output?.height == warp.region.height
            else { throw LocalFailure("Unexpected output dimensions.") }
            for point in frame.eyes.joined() {
                let pixel = ImagePoint(point.x, point.y)
                let error = try simd_distance(pixel, warp.source(warp.project(pixel)))
                roundTrip = max(roundTrip, error)
            }
            valid += 1
            coverage = min(coverage, report.coverage)
            residual = max(residual, report.residual)
        }

        var summary: String {
            String(
                format: "%d/%d valid, min coverage %.2f%%, max offset %.3f px, max coordinate round trip %.3g px",
                valid, total, coverage * 100, residual, roundTrip)
        }
    }
}
