import AppKit

/// The recording with fixation targets: a window on the complete screen with the menu bar shows one symbol at a time, and the arrow keys give the answers (DATA_AND_TRAINING.md section 3.1).
/// The window shows no camera image.
enum FixationRecording {
    static func run(_ run: RecordingRun?, session: URL?, targets: Int, scenario: RecordingScenario?) -> Never {
        MainActor.assumeIsolated {
            let application = NSApplication.shared
            application.setActivationPolicy(.regular)
            do {
                let controller = try FixationController(
                    run: run, directory: session, targets: targets, scenario: scenario)
                application.delegate = controller
                withExtendedLifetime(controller) { application.run() }
            } catch {
                if let run { Recording.end(run, failure: error.localizedDescription) }
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        // The controller ends the process, so the run loop does not return.
        if let run { Recording.end(run, failure: "The run loop ended.") }
        print("FAIL: the run loop ended")
        exit(1)
    }
}

@MainActor
private final class FixationController: NSObject, NSApplicationDelegate {
    /// Design value: the recording fails when the window is not the key window for this time, because the answers go to a different application.
    private static let keyWindowSeconds = 10.0

    private let initialDisplay: FixationDisplay
    private let run: RecordingRun?
    private let interval: RecordingWindow
    private let log: TargetLog?
    private var session: FixationSession
    private var lastKeyWindow: Double
    private let view = FixationView()
    private let renderer: TargetRenderer
    private var gate = PresentationGate()
    private var quality = QualityPrompt()
    private var closing = false
    private var finishing = false
    private var stoppedEarly = false
    private var chat: ChatCapture?
    private var pauseRequest: Double?
    private var lastOnset: Double?
    private var restDeadline: Double?
    private var warming: Double?
    private let window: NSWindow
    private var activity: NSObjectProtocol?

    init(run: RecordingRun?, directory: URL?, targets: Int, scenario: RecordingScenario?) throws {
        // The first screen has the menu bar. `NSScreen.main` is the screen of the key window, which can be a different application.
        guard let screen = NSScreen.screens.first,
            let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let mode = CGDisplayCopyDisplayMode(display)
        else { throw RecorderError.file("no screen for the targets") }
        guard run?.usesHostClock != false else {
            throw RecorderError.file("target recording requires host-clock camera timestamps")
        }
        renderer = try TargetRenderer()
        let millimeters = CGDisplayScreenSize(display)
        initialDisplay = FixationDisplay(
            id: display, frame: screen.frame, topInset: screen.safeAreaInsets.top,
            pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight), modeID: mode.ioDisplayModeID)
        self.run = run
        interval = run?.window ?? RecordingWindow(start: hostSeconds(), seconds: 86400)
        view.install(renderer.layer)
        if let run, let directory {
            log = try TargetLog(
                directory: directory,
                session: TargetSession(
                    sessionID: run.sessionID, symbolStyle: .arrow, scenario: scenario,
                    displayName: screen.localizedName,
                    widthPoints: screen.frame.width,
                    heightPoints: screen.frame.height,
                    topInsetPoints: initialDisplay.topInset, widthPixels: mode.pixelWidth,
                    heightPixels: mode.pixelHeight,
                    widthMillimeters: millimeters.width, heightMillimeters: millimeters.height,
                    symbolPoints: TargetRenderer.symbolPoints, captureTimestampsOnHostClock: run.usesHostClock))
        } else {
            log = nil
        }
        var generator = SystemRandomNumberGenerator()
        let now = hostSeconds()
        session = FixationSession(
            targets: scenario == nil ? FixationPlan.targets(count: targets, using: &generator) : [], start: now,
            scenario: scenario)
        lastKeyWindow = now
        window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        chat = try ChatCapture.begin(session: directory)
        super.init()
        configureWindow()
    }

    private func configureWindow() {
        // Above the menu bar and the Dock, and on each Space, so that each target position is visible.
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = view
        if let run, session.scenario != nil, CommandLine.arguments.contains("--session-day") {
            view.onPause = { [weak self] in self?.pauseCapture() }
            if let value = ProcessInfo.processInfo.environment["EYELEVEL_REST_SECONDS"],
                let seconds = Int(value), (1...3600).contains(seconds)
            {
                restDeadline = run.window.start + Double(seconds)
            }
        }
        view.onSpace = { [weak self] in self?.space() }
        view.onKey = { [weak self] in self?.key($0, at: $1) }
    }

    func applicationDidFinishLaunching(_: Notification) {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate()
        NSCursor.hide()
        renderer.layer.drawableSize = initialDisplay.pixels
        warming = hostSeconds()
        do { try renderer.prepare(view: view.surface) { [weak self] in self?.initialBackground() } } catch {
            end(failure: error.localizedDescription)
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated], reason: "A recording with fixation targets")
        let timer = Timer(
            timeInterval: 1.0 / 120, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        // The common modes, so that a menu of the Dock does not stop the timeouts.
        RunLoop.main.add(timer, forMode: .common)
    }

    private func initialBackground() {
        do {
            try renderer.present(nil, view: view.surface, inset: 0) { [weak self] time in
                guard let self, let start = self.warming else { return }
                let timing = TargetTiming(
                    requestedSeconds: start, presentedSeconds: time, confirmedSeconds: hostSeconds())
                guard timing.valid(after: start) else { return self.end(failure: "The initial display failed.") }
                self.warming = nil
                self.session.startPause(at: time)
            }
        } catch { end(failure: error.localizedDescription) }
    }

    /// A quit from the Dock ends the recording as the Escape key does.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        requestEnd()
        return .terminateLater
    }

    func applicationDidChangeScreenParameters(_: Notification) {
        if !displayMatches { end(failure: "The fixation display changed.") }
    }

    private var displayMatches: Bool {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first, let display = screen.deviceDescription[key] as? CGDirectDisplayID,
            let mode = CGDisplayCopyDisplayMode(display)
        else { return false }
        let current = FixationDisplay(
            id: display, frame: screen.frame, topInset: screen.safeAreaInsets.top,
            pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight), modeID: mode.ioDisplayModeID)
        return initialDisplay.matches(
            current, windowDisplay: window.screen?.deviceDescription[key] as? CGDirectDisplayID,
            windowFrame: window.frame)
    }

    @objc private func tick() {
        guard !finishing else { return }
        if let failure = run?.failure { return end(failure: failure) }
        if shouldStop() {
            requestEnd()
            return
        }
        if window.screen != NSScreen.screens.first || window.frame != initialDisplay.frame {
            return end(failure: "The fixation window changed.")
        }
        let now = hostSeconds()
        if let restDeadline, now >= restDeadline, !closing, !session.isFinished {
            pauseCapture()
        }
        if let started = warming ?? gate.pending?.requested { return waitForDisplay(since: started, now: now) }
        if let requested = pauseRequest, !closing, let run {
            finishPause(run, requested: requested, now: now)
            return
        }
        if closing || session.isFinished {
            requestEnd()
            return
        }
        advance(now)
    }

    private func waitForDisplay(since started: Double, now: Double) {
        if now - started > TargetTiming.limit { return end(failure: "No display confirmation.") }
        if !window.isKeyWindow { gate.interrupt() }
        if !interval.contains(now) { closing = true }
    }

    private func advance(_ now: Double) {
        switch interval.action(at: now, isKeyWindow: window.isKeyWindow) {
        case .end: requestEnd()
        case .interrupt:
            session.pauseAfterStep()
            submit(session.interrupt(at: now))
            if gate.pending == nil && session.prompt != nil { view.setFocusPrompt(true) }
            if now - lastKeyWindow >= Self.keyWindowSeconds {
                end(failure: "the target window lost the keyboard")
            }
        case .advance:
            lastKeyWindow = now
            view.setFocusPrompt(false)
            updateQuality(now)
            if session.prompt != nil { return }
            // A rehearsal has no camera.
            submit(session.tick(at: now, capturing: run.map { $0.lastFrameTime != nil } ?? true))
        }
    }

    private func space() {
        guard !closing, pauseRequest == nil, warming == nil, window.isKeyWindow, session.scenario != nil else { return }
        if view.guide.isHidden {
            session.pauseAfterStep()
        } else {
            view.guide.isHidden = true
            quality.resume()
            session.resume(at: hostSeconds())
        }
    }

    private func key(_ orientation: Orientation?, at time: Double) {
        guard let orientation, interval.contains(hostSeconds()) else {
            requestEnd()
            return
        }
        guard !closing, pauseRequest == nil, warming == nil, window.isKeyWindow else { return }
        if gate.pending != nil {
            gate.key(orientation, at: time)
            return
        }
        submit(session.answer(orientation, at: time))
    }

    private func submit(_ event: TargetEvent?) {
        guard let event else { return }
        do {
            let submission = try gate.submit(event, at: hostSeconds())
            let inset = initialDisplay.topInset
            try renderer.present(session.symbol, view: view.surface, inset: inset) { [weak self] time in
                self?.presented(submission, at: time)
            }
        } catch { end(failure: error.localizedDescription) }
    }

    private func presented(_ submission: TargetSubmission, at time: Double) {
        let key = gate.queuedKey
        let interrupted = gate.lostFocus || !window.isKeyWindow
        let now = hostSeconds()
        do {
            let event = try gate.confirm(submission, at: time, received: now)
            if event.kind == .shown { lastOnset = time }
            session.presented(event, at: time)
            try log?.append(event)
        } catch { return end(failure: error.localizedDescription) }
        if closing || session.isFinished || !interval.contains(now) {
            requestEnd()
            return
        }
        if interrupted {
            session.pauseAfterStep()
            submit(session.interrupt(at: now))
        } else if let key {
            submit(session.answer(key.0, at: key.1))
        }
    }

    private func requestEnd() {
        guard !finishing else { return }
        interval.stop(at: hostSeconds())
        if !session.isFinished { stoppedEarly = true }
        closing = true
        guard gate.pending == nil, warming == nil else { return }
        if let event = session.finish(at: hostSeconds(), cutoff: interval.deadline) {
            submit(event)
        } else {
            end()
        }
    }

    private func end(failure: String? = nil) {
        guard !finishing else { return }
        finishing = true
        interval.stop(at: hostSeconds())
        let reason = failure ?? (displayMatches ? nil : "The fixation display changed.")
        guard let run else {
            window.orderOut(nil)
            print(reason.map { "FAIL: " + $0 } ?? (stoppedEarly ? "Rehearsal stopped" : "Rehearsal complete"))
            exit(reason == nil ? 0 : 1)
        }
        Recording.end(run, failure: reason, log: log) { window.orderOut(nil) }
    }
}

/// A window without a title bar does not accept keys by default.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

extension FixationController {
    private func updateQuality(_ now: Double) {
        guard let plan = session.scenario else { return }
        let entering = session.prompt != nil && view.guide.isHidden
        guard quality.due(at: now, entering: entering) else { return }
        let state = run?.liveQuality
        if let state,
            quality.requestBreak(
                state, plan: plan, now: now, start: interval.start,
                prompting: session.prompt != nil)
        {
            session.pauseAfterStep()
        }
        guard let step = session.prompt else { return }
        let panel = state.map { quality.panel($0, window: interval, now: now, plan: plan) }
        if entering || panel != nil {
            view.prompt(step, plan: plan, recording: run != nil, panel: panel, reminder: session.needsAnswerReminder)
        }
    }

    private func shouldStop() -> Bool {
        guard !closing else { return false }
        if RecordingParent.hasExited { return true }
        switch chat?.poll(at: hostSeconds()) {
        case .stop: return true
        case .pause: pauseCapture()
        case nil: break
        }
        return false
    }

    private func pauseCapture() {
        guard !closing, !session.isFinished, run != nil, pauseRequest == nil else { return }
        pauseRequest = hostSeconds()
    }

    private func finishPause(_ run: RecordingRun, requested: Double, now: Double) {
        // Do not close the segment between a target onset and its first camera frame.
        switch interval.pauseAction(request: requested, now: now, lastFrame: run.lastFrameTime, onset: lastOnset) {
        case .wait: return
        case .close:
            run.pause(at: now)
            requestEnd()
        case .fail:
            end(failure: "Cannot pause without a frame for the current target.")
        }
    }

}
