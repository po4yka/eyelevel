import Foundation

/// An immutable join of the capture clock and one player timeline.
struct PlayerGaze: Sendable {
    struct Screen: Sendable {
        let session: String
        /// Report time at the start of the movie.
        let offset: Double
        let aspect: Double
    }

    struct Span: Sendable {
        let frames: ClosedRange<Int>
        let event: GazeEvent
    }

    struct Snapshot {
        let time: Double
        let history: ArraySlice<GazeTrace.Sample>
        let points: [CGPoint]
        let circles: [Circle]
        let active: GazeEvent?
        let outside: Bool
    }

    struct Circle {
        let center: CGPoint
        let seconds: Double
        let active: Bool
    }

    let onDisplay: Bool
    let timelineID: UUID
    let aspect: Double
    let screen: Screen?
    let session: String
    let samples: [GazeTrace.Sample]
    let spans: [Span]
    let fixationFrames: [Int]
    let saccadeFrames: [Int]
    private let matches: [Int?]
    private let breaks: Set<Int>
    private let events: [GazeEvent]

    init(input: AreaStudy.Input, display: [Int], timeline: PlayerTimeline, screen: Screen? = nil) throws {
        guard display.count == 2, display.allSatisfy({ $0 > 0 }), !input.samples.isEmpty else {
            throw LocalFailure("Missing display or gaze samples.")
        }
        let ratio = Double(display[0]) / Double(display[1])
        let indices: [Int?]
        if let screen {
            guard timeline.sessionID == nil, screen.session == input.session, screen.offset.isFinite,
                abs(screen.aspect / ratio - 1) < 0.005
            else {
                throw LocalFailure("Choose a full-screen movie with the same display aspect ratio.")
            }
            indices = Self.join(input.samples, timeline, offset: screen.offset)
            guard indices.contains(where: { $0 != nil }) else {
                throw LocalFailure("No gaze samples overlap the movie. Check the time alignment.")
            }
        } else {
            try Self.check(input, display: display, timeline: timeline)
            indices = input.samples.indices.map(Optional.some)
        }
        let mapped = Self.intervals(input.events, matches: indices)
        onDisplay = screen != nil || timeline.metadata?.screen != nil
        self.timelineID = timeline.id
        self.aspect = ratio
        self.screen = screen
        session = input.session
        samples = input.samples
        events = input.events
        spans = mapped
        fixationFrames = mapped.compactMap { $0.event.kind == .fixation ? $0.frames.lowerBound : nil }
        saccadeFrames = mapped.compactMap { $0.event.kind == .saccade ? $0.frames.lowerBound : nil }
        matches = indices
        if screen == nil {
            breaks = timeline.gaps
        } else {
            // Stop history at the first matched sample after each unmatched run.
            var boundaries = Set<Int>()
            for i in indices.indices where i == 0 || indices[i - 1] == nil {
                if let match = indices[i] { boundaries.insert(match) }
            }
            breaks = boundaries
        }
    }

    private static func check(_ input: AreaStudy.Input, display: [Int], timeline: PlayerTimeline) throws {
        guard let id = timeline.sessionID, UUID(uuidString: input.session) == id,
            timeline.displayPixels == display, input.samples.count == timeline.times.count
        else {
            throw LocalFailure("Session, display or frame count differs from this recording.")
        }
        for i in input.samples.indices {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard abs(input.samples[i].time - timeline.elapsed(i)) <= 0.000001 else {
                throw LocalFailure("Gaze and video clocks differ at frame \(i).")
            }
        }
    }

    @concurrent static func load(_ report: AccuracyReport, timeline: PlayerTimeline, screen: Screen?) async throws
        -> Self
    {
        let session = screen?.session ?? timeline.sessionID?.uuidString
        guard let display = report.displayPixels, let session,
            let input = report.studyInputs.first(where: { $0.session.caseInsensitiveCompare(session) == .orderedSame })
        else {
            throw LocalFailure(
                "No matching session with frame coordinates. Choose a personal evaluation with eye movements.")
        }
        if screen == nil {
            guard let key = timeline.metadata?.mode.cameraKey, report.camera == key else {
                throw LocalFailure("The recording and gaze report must have the same camera key.")
            }
        }
        return try Self(input: input, display: display, timeline: timeline, screen: screen)
    }

    private static func join(_ samples: [GazeTrace.Sample], _ timeline: PlayerTimeline, offset: Double) -> [Int?] {
        var cursor = 0
        return timeline.times.indices.map { i -> Int? in
            let time = timeline.elapsed(i) + offset
            while cursor + 1 < samples.count && samples[cursor + 1].time <= time + 1e-9 { cursor += 1 }
            let age = time - samples[cursor].time
            guard age >= -1e-9, age <= 0.1, time <= samples[samples.count - 1].time + 1e-9 else { return nil }
            return cursor
        }
    }

    private static func intervals(_ events: [GazeEvent], matches: [Int?]) -> [Span] {
        var spans = [Span]()
        var cursor = 0
        for event in events {
            while cursor < matches.count && (matches[cursor] ?? -1) < event.first { cursor += 1 }
            var index = cursor
            while index < matches.count, let sample = matches[index], sample <= event.last { index += 1 }
            if index > cursor { spans.append(Span(frames: cursor...(index - 1), event: event)) }
        }
        return spans
    }

    func snapshot(frame: Int, eye: GazeTrace.Eye, seconds: Double, firstFrame: Int = 0) -> Snapshot? {
        guard matches.indices.contains(frame), let end = matches[frame] else { return nil }
        guard matches.indices.contains(firstFrame), firstFrame <= frame else { return nil }
        // For an unmatched start the precomputed break bounds the backward scan.
        let lower = matches[firstFrame] ?? samples.startIndex
        let time = samples[end].time
        var points = [CGPoint]()
        var i = end
        while i >= lower && time - samples[i].time <= seconds && points.count < 600 {
            guard let point = samples[i].position(eye), Self.visible(point) else { break }
            points.append(point)
            guard i > 0, !breaks.contains(i), !samples[i].reset, samples[i].time - samples[i - 1].time <= 0.1 else {
                break
            }
            i -= 1
        }
        let start = end + 1 - points.count
        let positions = Array(points.reversed())
        let movements = overlapping(start, end)
        let circles = movements.compactMap { event -> Circle? in
            guard event.kind == .fixation else { return nil }
            let lower = max(start, event.first)
            let upper = min(end, event.last)
            let range = positions[(lower - start)...(upper - start)]
            let sum = range.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
            let center = CGPoint(x: sum.x / Double(range.count), y: sum.y / Double(range.count))
            return Circle(center: center, seconds: samples[upper].time - samples[lower].time, active: upper == end)
        }
        return Snapshot(
            time: time, history: samples[start..<(end + 1)], points: positions, circles: circles,
            active: movements.last(where: { $0.last >= end }),
            outside: points.isEmpty && samples[end].position(eye) != nil)
    }

    private static func visible(_ point: CGPoint) -> Bool {
        (0...1).contains(point.x) && (0...1).contains(point.y)
    }

    private func overlapping(_ start: Int, _ end: Int) -> ArraySlice<GazeEvent> {
        guard start <= end else { return [] }
        var low = 0
        var high = events.count
        while low < high {
            let mid = (low + high) / 2
            if events[mid].last < start { low = mid + 1 } else { high = mid }
        }
        return events[low...].prefix { $0.first <= end }
    }
}
