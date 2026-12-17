import AppKit

/// The recording with fixation targets: a window on the complete screen with the menu bar shows one symbol at a time, and the arrow keys give the answers (DATA_AND_TRAINING.md section 3.1).
/// The window shows no camera image.
enum FixationRecording {
    static func run(_ run: RecordingRun, session: URL, targets: Int) -> Never {
        MainActor.assumeIsolated {
            let application = NSApplication.shared
            application.setActivationPolicy(.regular)
            do {
                let controller = try FixationController(
                    run: run, directory: session, targets: targets)
                application.delegate = controller
                application.run()
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        // The controller ends the process, so the run loop does not return.
        print("FAIL: the run loop ended")
        exit(1)
    }
}

@MainActor
private final class FixationController: NSObject, NSApplicationDelegate {
    /// Design value: the recording fails when the window is not the key window for this time, because the answers go to a different application.
    private static let keyWindowSeconds = 10.0

    private let initialDisplay: FixationDisplay
    private let run: RecordingRun
    private let log: TargetLog
    private var session: FixationSession
    private var lastKeyWindow: Double
    private let view = FixationView()
    private let renderer: TargetRenderer
    private var gate = PresentationGate()
    private var closing = false
    private var warming: Double?
    private let window: NSWindow
    private var activity: NSObjectProtocol?

    init(run: RecordingRun, directory: URL, targets: Int) throws {
        // The first screen has the menu bar. `NSScreen.main` is the screen of the key window, which can be a different application.
        guard let screen = NSScreen.screens.first,
            let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let mode = CGDisplayCopyDisplayMode(display)
        else { throw RecorderError.file("no screen for the targets") }
        guard run.usesHostClock else {
            throw RecorderError.file("target recording requires host-clock camera timestamps")
        }
        renderer = try TargetRenderer()
        let millimeters = CGDisplayScreenSize(display)
        initialDisplay = FixationDisplay(
            id: display, frame: screen.frame, topInset: screen.safeAreaInsets.top,
            pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight), modeID: mode.ioDisplayModeID)
        self.run = run
        view.layer = renderer.layer
        view.wantsLayer = true
        log = try TargetLog(
            directory: directory,
            session: TargetSession(
                sessionID: run.sessionID, displayName: screen.localizedName, widthPoints: screen.frame.width,
                heightPoints: screen.frame.height,
                topInsetPoints: initialDisplay.topInset, widthPixels: mode.pixelWidth, heightPixels: mode.pixelHeight,
                widthMillimeters: millimeters.width, heightMillimeters: millimeters.height,
                symbolPoints: TargetRenderer.symbolPoints, captureTimestampsOnHostClock: run.usesHostClock))
        var generator = SystemRandomNumberGenerator()
        let now = hostSeconds()
        session = FixationSession(targets: FixationPlan.targets(count: targets, using: &generator), start: now)
        lastKeyWindow = now
        window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        // Above the menu bar and the Dock, and on each Space, so that each target position is visible.
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = view
        view.onKey = { [weak self] in self?.key($0, at: $1) }
    }

    func applicationDidFinishLaunching(_: Notification) {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate()
        NSCursor.hide()
        renderer.layer.drawableSize = initialDisplay.pixels
        warming = hostSeconds()
        do { try renderer.prepare(view: view) { [weak self] in self?.initialBackground() } } catch {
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
            try renderer.present(nil, size: view.bounds.size, inset: 0) { [weak self] time in
                guard let self, let start = self.warming else { return }
                let timing = TargetTiming(
                    requestedSeconds: start, presentedSeconds: time, confirmedSeconds: hostSeconds())
                guard timing.valid(after: start) else { self.end(failure: "The initial display failed.") }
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
        if let failure = run.failure { end(failure: failure) }
        if window.screen != NSScreen.screens.first || window.frame != initialDisplay.frame {
            end(failure: "The fixation window changed.")
        }
        let now = hostSeconds()
        if let started = warming ?? gate.pending?.requested {
            if now - started > TargetTiming.limit { end(failure: "No display confirmation.") }
            if !window.isKeyWindow { gate.interrupt() }
            if !run.window.contains(now) { closing = true }
            return
        }
        if closing || session.isFinished {
            requestEnd()
            return
        }
        advance(now)
    }

    private func advance(_ now: Double) {
        switch run.window.action(at: now, isKeyWindow: window.isKeyWindow) {
        case .end: requestEnd()
        case .interrupt:
            submit(session.interrupt(at: now))
            if now - lastKeyWindow >= Self.keyWindowSeconds {
                end(failure: "the target window lost the keyboard")
            }
        case .advance:
            lastKeyWindow = now
            submit(session.tick(at: now))
        }
    }

    private func key(_ orientation: Orientation?, at time: Double) {
        guard let orientation, run.window.contains(hostSeconds()) else {
            requestEnd()
            return
        }
        guard !closing, warming == nil, window.isKeyWindow else { return }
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
            try renderer.present(session.visible, size: view.bounds.size, inset: inset) { [weak self] time in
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
            session.presented(event, at: time)
            try log.append(event)
        } catch { end(failure: error.localizedDescription) }
        if closing || session.isFinished || !run.window.contains(now) {
            requestEnd()
            return
        }
        if interrupted {
            submit(session.interrupt(at: now))
        } else if let key {
            submit(session.answer(key.0, at: key.1))
        }
    }

    private func requestEnd() {
        closing = true
        guard gate.pending == nil, warming == nil else { return }
        if let event = session.finish(at: hostSeconds()) { submit(event) } else { end() }
    }

    private func end(failure: String? = nil) -> Never {
        let reason = failure ?? (displayMatches ? nil : "The fixation display changed.")
        window.orderOut(nil)
        do {
            let digest = try log.close()
            Recording.end(run, failure: reason, targetsSHA256: digest)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}

/// A window without a title bar does not accept keys by default.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class FixationView: NSView {
    var onKey: ((Orientation?, Double) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        // The key codes of the arrow keys and of Escape. Each other key has no effect.
        let keys: [UInt16: Orientation?] = [123: .left, 124: .right, 125: .down, 126: .up, 53: nil]
        // A key that the user holds is one answer.
        guard !event.isARepeat, let key = keys[event.keyCode] else { return }
        // The event has the time of the press since the start of the system. The handler can run later.
        onKey?(key, hostSeconds() - (ProcessInfo.processInfo.systemUptime - event.timestamp))
    }
}
