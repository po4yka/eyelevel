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
    private(set) var processed = 0
    private(set) var paired = 0
    private(set) var rate: Double?
    private(set) var skipped = 0
    @ObservationIgnored private var worker: Task<Void, Never>?
    private var first = 0.0

    func begin(_ session: LiveGazeRun) {
        run = session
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
                    self.reading = sample.current(at: now) ? sample : nil
                    if self.reading?.paired != nil { self.paired += 1 }
                }
            } catch {
                if !Task.isCancelled { session.input.fail(error.localizedDescription) }
            }
        }
    }

    func check() -> String? {
        guard let run else { return nil }
        if let reading, !reading.current(at: hostSeconds()) { self.reading = nil }
        if !run.displayMatches { return "Display changed. Restore the calibrated display and start again." }
        return run.input.error
    }

    func end() async {
        reading = nil
        let task = worker
        worker = nil
        task?.cancel()
        await task?.value
        run = nil
    }
}
