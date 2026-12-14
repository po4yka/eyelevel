import Testing

struct FrameStatisticsTests {
    @Test("Nearest-rank percentile")
    func percentile() {
        let values = (1...100).map(Double.init).shuffled()
        #expect(FrameStatistics.percentile(values, 0.5) == 50)
        #expect(FrameStatistics.percentile(values, 0.95) == 95)
        #expect(FrameStatistics.percentile(values, 1) == 100)
        #expect(FrameStatistics.percentile([7], 0.95) == 7)
        #expect(FrameStatistics.percentile([], 0.5) == nil)
    }

    @Test("Frames are counted in complete windows only")
    func framesPerWindow() {
        // Windows of 10 s from 100 s to 125 s: two complete windows. The frame at 121 s is after the last complete window.
        let times: [Double] = [99, 100, 105, 109.9, 110, 119, 121]
        #expect(FrameStatistics.framesPerWindow(times, start: 100, end: 125, window: 10) == [3, 2])
        #expect(FrameStatistics.framesPerWindow(times, start: 100, end: 105, window: 10).isEmpty)
    }

    @Test("Equal neighbors as runs")
    func runs() {
        #expect(FrameStatistics.runs(["a", "a", "b", "a"]) == "a x2, b x1, a x1")
        #expect(FrameStatistics.runs([]).isEmpty)
    }

    @Test("Longest gap between frames")
    func longestGap() {
        #expect(FrameStatistics.longestGap([3, 1, 1.5, 2]) == 1)
        #expect(FrameStatistics.longestGap([1]) == nil)
    }
}
