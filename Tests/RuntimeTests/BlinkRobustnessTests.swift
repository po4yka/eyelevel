import Testing

struct BlinkRobustnessTests {
    private func readings(_ values: [LidPair]) -> [BlinkReading] {
        var detector = BlinkDetector(input: .vision)
        return values.enumerated().map { detector.update($1, index: $0, time: Double($0) / 30) }
    }

    @Test func isolatedWideContour() {
        let normal = LidPair(0.17, 0.17)
        let values = [normal, normal, LidPair(0.48, 0.48), normal, normal, LidPair(0.24, 0.24)]
        let result = readings(values)
        #expect(result.compactMap(\.event).isEmpty)
        #expect(result[3].phase != .closed)
    }

    @Test func mismatchedOpenings() {
        let values = [
            LidPair(0.35, 0.08), LidPair(0.08, 0.35), LidPair(0.12, 0.12), LidPair(0.09, 0.09), LidPair(0.3, 0.3),
        ]
        #expect(readings(values).compactMap(\.event).isEmpty)
    }

    @Test func simultaneousDepth() {
        let values = [LidPair(0.3, 0.3), LidPair(0.17, 0.17), LidPair(0.04, 0.21), LidPair(0.3, 0.3)]
        #expect(readings(values).compactMap(\.event).isEmpty)
    }
}
