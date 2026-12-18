import Foundation
import Observation

@MainActor
@Observable
final class PlayerModel {
    private var engine = PlayerEngine()
    private var active: Task<Void, Never>?
    private var pending = false
    private var rendering = false
    private(set) var url: URL?
    private(set) var timeline: PlayerTimeline?
    private(set) var frame: PlayerFrame?
    private(set) var index = 0
    private(set) var playing = false
    private(set) var error: String?
    private(set) var mode = PlayerMode.source
    private var proxies: URL?
    private(set) var track: BlinkTrack?
    private(set) var scanProgress: Int?
    private enum Scan {
        case detectors(ClosedRange<Int>)
        case quality
        case blinks(BlinkTrack.Input)
    }
    private var scanInput: Scan?
    private(set) var comparisonScan: DetectorScan?
    private(set) var scanTotal = 0
    private(set) var quality: ReviewScan?
    private(set) var marks = [Int]()
    private(set) var reference: PlayerFrame?
    private(set) var gaze: PlayerGaze?

    func videoSource() -> GazeVideo? {
        guard let timeline, gaze != nil || timeline.metadata?.audio != nil, mode == .source, let frame,
            scanProgress == nil
        else { return nil }
        if playing { toggle() }
        return GazeVideo(
            engine: engine, timeline: timeline, gaze: gaze, current: frame,
            selection: lower...upper)
    }

    func attach(_ track: PlayerGaze?) {
        guard track == nil || track?.timelineID == timeline?.id else { return }
        gaze = track
        if track != nil && mode != .source { select(.source) }
    }

    func mark() {
        guard timeline != nil else { return }
        if let i = marks.firstIndex(of: index) {
            marks.remove(at: i)
        } else {
            marks.append(index)
            marks.sort()
        }
    }

    func pin() {
        if reference != nil {
            reference = nil
        } else if let frame {
            reference = PlayerFrame(index: frame.index, source: frame.source, decodeMS: frame.decodeMS)
        }
    }

    func repeatRange(_ range: Range<Int>) {
        guard let timeline, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= timeline.times.count else {
            return
        }
        lower = range.lowerBound
        upper = range.upperBound - 1
        loop = true
        seek(lower)
    }

    func scanDetectors() {
        guard mode == .detectors, timeline != nil, scanProgress == nil else { return }
        scanInput = .detectors(lower...upper)
        playing = false
        request()
    }

    func scanQuality() {
        guard timeline != nil, scanProgress == nil else { return }
        scanInput = .quality
        playing = false
        request()
    }

    func scan(_ input: BlinkTrack.Input) {
        guard timeline != nil, mode == .blinks else { return }
        scanInput = .blinks(input)
        playing = false
        request()
    }

    func cancelScan() {
        scanInput = nil
        stop()
        request()
    }

    private func analyze(_ timeline: PlayerTimeline) async throws {
        let input = scanInput
        scanInput = nil
        guard let input else { return }
        scanTotal = timeline.times.count
        scanProgress = 0
        defer { scanProgress = nil }
        let update: @Sendable (Int) async -> Void = { [weak self] count in
            await self?.progress(count)
        }
        switch input {
        case .detectors(let range):
            scanTotal = range.count
            let result = try await engine.scanDetectors(timeline, range: range, progress: update)
            try Task.checkCancellation()
            comparisonScan = result
        case .quality:
            let result = try await engine.scanQuality(timeline, progress: update)
            try Task.checkCancellation()
            quality = result
        case .blinks(let source):
            let result = try await engine.scanBlinks(timeline, input: source, progress: update)
            try Task.checkCancellation()
            track = result
        }
    }

    private func progress(_ count: Int) {
        if !Task.isCancelled { scanProgress = count }
    }

    private(set) var settings = NormalizationOptions()

    func configure(_ options: NormalizationOptions) {
        settings = options
        seek(index)
    }

    var speed = 1.0
    var loop = false
    var lower = 0
    var upper = 0

    func open(_ file: URL) {
        track = nil
        quality = nil
        comparisonScan = nil
        marks = []
        reference = nil
        gaze = nil
        scanInput = nil
        settings.profile = nil
        url = file
        timeline = nil
        loop = false
        lower = 0
        upper = 0
        seek(0)
    }

    func select(_ mode: PlayerMode, directory: URL? = nil) {
        scanInput = nil
        if mode == .blinks, track == nil, timeline?.hasOpenings == true { scanInput = .blinks(.measurements) }
        self.mode = mode
        proxies = directory
        seek(index)
    }

    func seek(_ target: Int) {
        index = min(max(0, target), (timeline?.times.count ?? 1) - 1)
        playing = false
        frame = nil
        request()
    }

    func toggle() {
        if playing {
            // Let an active calculation publish once. Never abandon advanced detector state.
            playing = false
            if !rendering { stop() }
            return
        }
        if rendering && active?.isCancelled == false {
            playing = true
            return
        }
        guard let timeline else { return }
        if loop && !(lower...upper).contains(index) { index = lower }
        if !loop && index == timeline.times.count - 1 { index = 0 }
        if frame?.index != index { frame = nil }
        playing = true
        request()
    }

    func close() {
        stop()
        track = nil
        quality = nil
        comparisonScan = nil
        marks = []
        reference = nil
        gaze = nil
        scanInput = nil
        engine = PlayerEngine()
        url = nil
        frame = nil
        timeline = nil
        error = nil
    }

    func stop() {
        playing = false
        pending = false
        active?.cancel()
    }

    /// Only the last request waits for the current decode or GPU work.
    private func request() {
        error = nil
        if let active {
            pending = true
            active.cancel()
            return
        }
        guard let url else { return }
        active = Task {
            defer {
                active = nil
                if pending {
                    pending = false
                    request()
                }
            }
            do {
                if timeline == nil {
                    let loaded = try await engine.open(url)
                    try Task.checkCancellation()
                    timeline = loaded
                    if mode == .blinks && loaded.hasOpenings { scanInput = .blinks(.measurements) }
                    upper = loaded.times.count - 1
                }
                if let timeline {
                    try await analyze(timeline)
                    try await run(timeline)
                }
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    playing = false
                }
            }
        }
    }

}

extension PlayerModel {
    private func nextIndex(_ timeline: PlayerTimeline, after index: Int) -> Int? {
        timeline.next(after: index, loop: loop ? lower...upper : nil)
    }

    private func nextDeadline(
        _ timeline: PlayerTimeline, from index: Int, to next: Int, start: ContinuousClock.Instant = .now
    ) -> ContinuousClock.Instant {
        let interval = next > index ? timeline.elapsed(next) - timeline.elapsed(index) : 1.0 / 30
        return start.advanced(by: .seconds(max(0, interval) / speed))
    }

    private func run(_ timeline: PlayerTimeline) async throws {
        var target = index
        var deadline = ContinuousClock.now
        if playing, frame?.index == index, let next = nextIndex(timeline, after: index) {
            deadline = nextDeadline(timeline, from: index, to: next)
            target = next
        }
        while true {
            if deadline > .now { try await Task.sleep(until: deadline, clock: .continuous) }
            try Task.checkCancellation()
            let started = ContinuousClock.now
            rendering = true
            defer { rendering = false }
            let cached = mode == .detectors ? comparisonScan?.sample(at: target) : nil
            let displayMode = cached != nil || (mode == .blinks && track != nil) ? PlayerMode.source : mode
            var result = try await engine.frame(target, mode: displayMode, proxies: proxies, settings: settings)
            try Task.checkCancellation()
            if let cached { result.comparison = cached }
            frame = result
            index = target
            guard playing, let next = nextIndex(timeline, after: target)
            else {
                playing = false
                return
            }
            deadline = nextDeadline(timeline, from: target, to: next, start: started)
            target = next
        }
    }
}
