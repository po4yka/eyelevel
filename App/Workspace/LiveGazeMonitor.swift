import SwiftUI

struct LiveGazeRun: Sendable {
    let plan: LiveGazePlan
    let publish: Bool
    let input = LiveGazeInput()

    @MainActor var displayMatches: Bool {
        guard let screen = NSScreen.screens.first,
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let mode = CGDisplayCopyDisplayMode(id)
        else { return false }
        let display = plan.display
        return screen.localizedName == display.displayName && screen.frame.width == display.widthPoints
            && screen.frame.height == display.heightPoints && screen.safeAreaInsets.top == display.topInsetPoints
            && mode.pixelWidth == display.widthPixels && mode.pixelHeight == display.heightPixels
    }
}

@MainActor @Observable
final class LiveGazeMonitor {
    private(set) var run: LiveGazeRun?
    private(set) var reading: LiveGazeReading?
    private(set) var original: LiveGazeReading?
    var mode: GazeStabilizer.Mode = .balanced {
        didSet {
            guard mode != oldValue else { return }
            filter = nil
            if let original, original.current(at: hostSeconds()) { reading = original } else { clear() }
        }
    }
    @ObservationIgnored private var filter: GazeStabilizer?
    @ObservationIgnored private var detector: GazeEventDetector?
    private(set) var activity = GazeEventDetector.Reading(phase: .unavailable)
    private(set) var fixations = 0
    private(set) var saccades = 0
    private(set) var lastSaccade: GazeEvent?
    private(set) var processed = 0
    private(set) var paired = 0
    private(set) var rate: Double?
    private(set) var skipped = 0
    @ObservationIgnored private var worker: Task<Void, Never>?
    private var first = 0.0

    func begin(_ session: LiveGazeRun) {
        clear()
        run = session
        fixations = 0
        saccades = 0
        lastSaccade = nil
        processed = 0
        paired = 0
        skipped = 0
        rate = nil
        first = hostSeconds()
        worker = Task { [weak self] in
            do {
                try await LiveGazeDetector.run(session.input, plan: session.plan) { [weak self] sample in
                    guard !Task.isCancelled, let self, self.run?.input === session.input else { return }
                    self.processed += 1
                    self.skipped = sample.index + 1 - self.processed
                    let now = hostSeconds()
                    if now - self.first >= 1 { self.rate = Double(self.processed) / (now - self.first) }
                    if sample.current(at: now) { self.display(sample) } else { self.clear() }
                    if self.reading?.paired != nil { self.paired += 1 }
                }
            } catch {
                if !Task.isCancelled { session.input.fail(error.localizedDescription) }
            }
        }
    }

    @ObservationIgnored private var history = GazeHistory()
    private(set) var trailEvents = [GazeEvent]()
    private(set) var trail = [GazeTrace.Sample]()

    private func clear() {
        history = GazeHistory()
        trail = []
        trailEvents = []
        detector = nil
        activity = .init(phase: .unavailable)
        original = nil
        reading = nil
        filter = nil
    }

    private func display(_ sample: LiveGazeReading) {
        guard let screen = run?.plan.display else { return }
        if detector == nil { detector = GazeEventDetector(width: screen.widthPixels, height: screen.heightPixels) }
        if let result = detector?.update(sample.measurement, index: sample.index) {
            if result.phase == .fixation && activity.phase != .fixation { fixations += 1 }
            if result.phase == .saccade {
                saccades += 1
                lastSaccade = result.event
            }
            activity = result
        }
        history.append(
            .init(time: sample.timestamp, reset: sample.reset, right: sample.right.point, left: sample.left.point),
            event: activity.event)
        if history.samples.count == 1 || sample.timestamp - (trail.last?.time ?? 0) >= 0.16 {
            trail = history.samples
            trailEvents = history.fixations
        }
        original = sample
        var active = filter ?? GazeStabilizer(width: screen.widthPixels, height: screen.heightPixels, mode: mode)
        reading = sample.stabilized(using: &active)
        filter = active
    }

    func check() -> String? {
        guard let run else { return nil }
        if let reading, !reading.current(at: hostSeconds()) { clear() }
        if !run.displayMatches { return "Display changed. Restore the calibrated display and start again." }
        return run.input.error
    }

    func end() async {
        clear()
        lastSaccade = nil
        let task = worker
        worker = nil
        task?.cancel()
        await task?.value
        run = nil
    }
}
