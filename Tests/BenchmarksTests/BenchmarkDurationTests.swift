import Testing

struct BenchmarkDurationTests {
    @Test("A measurement has a finite positive duration of at most one day")
    func duration() {
        for invalid in ["", "inf", "-inf", "nan", "1e999", "0", "-1", "86400.1"] {
            #expect(BenchmarkDuration.seconds(invalid) == nil)
        }
        #expect(BenchmarkDuration.seconds("0.5") == 0.5)
        #expect(BenchmarkDuration.seconds("86400") == 86_400)
    }

    @Test("A window that contains only warm-up frames fails")
    func emptyWindow() throws {
        #expect(throws: BenchmarkDuration.EmptyWindow.self) { try BenchmarkDuration.requireSamples(0) }
        try BenchmarkDuration.requireSamples(1)
    }

    @Test("Output checks do not count as a late prediction or a tensor copy")
    func proxyTiming() {
        let timing = ProxyTiming(completed: 10, validated: 15)
        #expect(timing.late(deadline: 9))
        #expect(!timing.late(deadline: 10))
        #expect(!timing.late(deadline: 11))
        #expect(timing.validation == 5)
        #expect(timing.copies(inputSeconds: 1, outputFinished: 17) == 3)
    }
}
