import Foundation
import Testing

struct AreaStudyTests {
    private let left = GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1))

    private func sample(_ time: Double, _ x: Double?, reset: Bool = false) -> GazeTrace.Sample {
        .init(time: time, reset: reset, right: x.map { CGPoint(x: $0, y: 0.4) }, left: nil)
    }

    private func input(_ id: String, _ day: String, _ samples: [GazeTrace.Sample]) -> AreaStudy.Input {
        .init(session: id, day: day, scenario: "grid", fit: "fit", samples: samples, events: [])
    }

    @Test func alignedIntervals() async throws {
        let a = input("A", "2026-02-02", [sample(0, 0.1), sample(0.08, 0.9)])
        let b = input("B", "2026-02-03", [sample(0, 0.9), sample(0.03, 0.9), sample(0.09, 0.9)])
        let study = try await AreaStudy.analyze([b, a], areas: [left], display: [2000, 1000], eye: .right, bins: 5)
        #expect(study.sessions.map(\.session) == ["A", "B"])
        let bins = study.sessions[0].intervals
        #expect(bins[0].share(0) == 1)
        #expect(abs((bins[2].share(0) ?? 0) - 0.5) < 1e-9)
        #expect(bins[4].share(0) == 0)
        for result in study.sessions {
            for i in result.distribution.rows.indices {
                let seconds = result.intervals.reduce(0) { $0 + $1.seconds[i] }
                #expect(abs(seconds - result.distribution.rows[i].seconds) < 1e-9)
            }
        }
        let export = study.export(first: 0, second: 1)
        #expect(export.differences["Share (pp)"] == [-50, 50])
        #expect(export.differences["First visit (s)"]?.first == .some(nil))
        #expect(study.export(first: 1, second: 0).differences["Share (pp)"] == [50, -50])
        let data = try JSONEncoder().encode(export)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("samples") && !json.contains("vertices"))
    }

    @Test func gapsAreNotZero() async throws {
        let source = input(
            "A", "2026-01-02",
            [
                sample(0, 0.2), sample(0.05, 0.3), sample(0.1, nil), sample(0.16, -1),
                sample(0.33, 0.2), sample(0.36, 0.7, reset: true), sample(0.4, 0.8),
            ])
        let study = try await AreaStudy.analyze([source], areas: [left], display: [800, 600], eye: .right, bins: 5)
        let result = study.sessions[0]
        #expect(result.intervals.map { $0.share(0) } == [1, nil, nil, nil, 0])
        #expect(result.missing == 1 && result.offscreen == 1)
        #expect(abs(result.distribution.total - 0.09) < 1e-9)
        #expect(study.export(first: 0, second: 0).differences.isEmpty)
        let empty = try await AreaStudy.analyze([source], areas: [left], display: [800, 600], eye: .left, bins: 10)
        for metric in AreaStudy.Metric.allCases {
            #expect(metric.delta(result, empty.sessions[0], at: 0) == nil)
        }
    }

    @Test func duplicateAndInvalidIntervals() async {
        let source = input("A", "2026-02-02", [sample(0, 0.1), sample(0.04, 0.2)])
        await #expect(throws: CocoaError.self) {
            try await AreaStudy.analyze([source, source], areas: [left], display: [800, 600], eye: .right, bins: 5)
        }
        await #expect(throws: CocoaError.self) {
            try await AreaStudy.analyze([source], areas: [left], display: [800, 600], eye: .right, bins: 0)
        }
    }
}
