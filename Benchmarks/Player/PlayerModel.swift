import Foundation
import Observation

@MainActor
@Observable
final class PlayerModel {
    private var engine = PlayerEngine()
    private var active: Task<Void, Never>?
    private var pending = false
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
    private var scanInput: BlinkTrack.Input?

    func scan(_ input: BlinkTrack.Input) {
        guard timeline != nil, mode == .blinks else { return }
        scanInput = input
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
        scanProgress = 0
        defer { scanProgress = nil }
        let result = try await engine.scanBlinks(timeline, input: input) { [weak self] count in
            await self?.progress(count)
        }
        try Task.checkCancellation()
        track = result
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
        if mode == .blinks, track == nil, timeline?.hasOpenings == true { scanInput = .measurements }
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
            stop()
            if let frame { index = frame.index }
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
                    if mode == .blinks && loaded.hasOpenings { scanInput = .measurements }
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

    private func run(_ timeline: PlayerTimeline) async throws {
        var target = index
        var deadline = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let displayMode = mode == .blinks && track != nil ? PlayerMode.source : mode
            let result = try await engine.frame(target, mode: displayMode, proxies: proxies, settings: settings)
            try Task.checkCancellation()
            if deadline > .now { try await Task.sleep(until: deadline, clock: .continuous) }
            try Task.checkCancellation()
            frame = result
            index = target
            guard playing, let next = timeline.next(after: target, loop: loop ? lower...upper : nil)
            else {
                playing = false
                return
            }
            let interval = next > target ? timeline.elapsed(next) - timeline.elapsed(target) : 1.0 / 30
            deadline = max(deadline, .now).advanced(by: .seconds(max(0, interval) / speed))
            target = next
        }
    }
}
