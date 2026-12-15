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
    private let window: NSWindow
    private var activity: NSObjectProtocol?

    init(run: RecordingRun, directory: URL, targets: Int) throws {
        // The first screen has the menu bar. `NSScreen.main` is the screen of the key window, which can be a different application.
        guard let screen = NSScreen.screens.first,
            let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let mode = CGDisplayCopyDisplayMode(display)
        else { throw RecorderError.file("no screen for the targets") }
        let millimeters = CGDisplayScreenSize(display)
        initialDisplay = FixationDisplay(
            id: display, frame: screen.frame, topInset: screen.safeAreaInsets.top,
            pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight), modeID: mode.ioDisplayModeID)
        self.run = run
        view.topInset = screen.safeAreaInsets.top
        log = try TargetLog(
            directory: directory,
            session: TargetSession(
                sessionID: run.sessionID, displayName: screen.localizedName, widthPoints: screen.frame.width,
                heightPoints: screen.frame.height,
                topInsetPoints: view.topInset, widthPixels: mode.pixelWidth, heightPixels: mode.pixelHeight,
                widthMillimeters: millimeters.width, heightMillimeters: millimeters.height,
                symbolPoints: FixationView.symbolPoints, captureTimestampsOnHostClock: run.usesHostClock))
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
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated], reason: "A recording with fixation targets")
        let timer = Timer(
            timeInterval: 1.0 / 120, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        // The common modes, so that a menu of the Dock does not stop the timeouts.
        RunLoop.main.add(timer, forMode: .common)
    }

    /// A quit from the Dock ends the recording as the Escape key does.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        end()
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
        switch run.window.action(at: now, isKeyWindow: window.isKeyWindow) {
        case .end: end()
        case .interrupt:
            record(session.interrupt(at: now))
            if session.isFinished { end() }
            if now - lastKeyWindow >= Self.keyWindowSeconds {
                end(failure: "the target window was not the key window for \(Self.keyWindowSeconds) s")
            }
        case .advance:
            lastKeyWindow = now
            record(session.tick(at: now))
        }
        if session.isFinished { end() }
    }

    /// No orientation is the Escape key, which ends the recording.
    private func key(_ orientation: Orientation?, at time: Double) {
        guard let orientation, run.window.contains(hostSeconds()) else { end() }
        record(session.answer(orientation, at: time))
        if session.isFinished { end() }
    }

    private func record(_ event: TargetEvent?) {
        guard let event else { return }
        do {
            try log.append(event)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
        view.target = session.visible
    }

    private func end(failure: String? = nil) -> Never {
        let reason = failure ?? (displayMatches ? nil : "The fixation display changed.")
        record(session.finish(at: hostSeconds()))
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

/// Draws a Landolt ring: a ring with a gap on one side. The gap is readable only when the user fixates the symbol.
private final class FixationView: NSView {
    /// Design value: the outer diameter. The line and the gap are one fifth of it.
    static let symbolPoints = 28.0

    var target: FixationTarget? { didSet { needsDisplay = true } }
    /// The height of the camera housing at the top of the screen. No target is behind it.
    var topInset = 0.0
    /// An arrow key or Escape, with the time of the key press on the host clock.
    var onKey: ((Orientation?, Double) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_: NSRect) {
        let background = NSColor(white: 0.5, alpha: 1)
        background.setFill()
        bounds.fill()
        guard let target else { return }
        let center = CGPoint(x: target.x * bounds.width, y: topInset + target.y * (bounds.height - topInset))
        let unit = Self.symbolPoints / 5
        let ring = NSBezierPath(
            ovalIn: CGRect(x: center.x - 2 * unit, y: center.y - 2 * unit, width: 4 * unit, height: 4 * unit))
        ring.lineWidth = unit
        NSColor.black.setStroke()
        ring.stroke()
        // The gap goes from the center through the line. The view is flipped, so up is a smaller y.
        let gap: CGRect =
            switch target.orientation {
            case .up: CGRect(x: center.x - unit / 2, y: center.y - 3 * unit, width: unit, height: 3 * unit)
            case .down: CGRect(x: center.x - unit / 2, y: center.y, width: unit, height: 3 * unit)
            case .left: CGRect(x: center.x - 3 * unit, y: center.y - unit / 2, width: 3 * unit, height: unit)
            case .right: CGRect(x: center.x, y: center.y - unit / 2, width: 3 * unit, height: unit)
            }
        background.setFill()
        gap.fill()
    }

    override func keyDown(with event: NSEvent) {
        // The key codes of the arrow keys and of Escape. Each other key has no effect.
        let keys: [UInt16: Orientation?] = [123: .left, 124: .right, 125: .down, 126: .up, 53: nil]
        // A key that the user holds is one answer.
        guard !event.isARepeat, let key = keys[event.keyCode] else { return }
        // The event has the time of the press since the start of the system. The handler can run later.
        onKey?(key, hostSeconds() - (ProcessInfo.processInfo.systemUptime - event.timestamp))
    }
}
