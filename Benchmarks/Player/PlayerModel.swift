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
        settings.profile = nil
        url = file
        timeline = nil
        loop = false
        lower = 0
        upper = 0
        seek(0)
    }

    func select(_ mode: PlayerMode, directory: URL? = nil) {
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
                    upper = loaded.times.count - 1
                }
                if let timeline { try await run(timeline) }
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
            let result = try await engine.frame(target, mode: mode, proxies: proxies, settings: settings)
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
