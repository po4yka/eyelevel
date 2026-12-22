import AppKit

/// Exercise the actual display path without permission for a camera or keyboard input.
@MainActor
final class TargetTimingCheck: NSObject, NSApplicationDelegate {
    private let renderer: TargetRenderer
    private let window: NSWindow
    private var transitions = 0
    private var last = 0.0

    static func run() -> Never {
        do {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let check = try TargetTimingCheck(renderer: TargetRenderer())
            app.delegate = check
            withExtendedLifetime(check) { app.run() }
        } catch { fail(error.localizedDescription) }
        fail("The display check stopped.")
    }

    init(renderer: TargetRenderer) {
        self.renderer = renderer
        let frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let view = FixationView(frame: frame)
        view.install(renderer.layer)
        window.contentView = view
        window.center()
    }

    func applicationDidFinishLaunching(_: Notification) {
        window.orderFrontRegardless()
        renderer.layer.drawableSize = window.convertToBacking(window.frame).size
        DispatchQueue.main.asyncAfter(deadline: .now() + TargetTiming.limit) { [self] in
            if transitions == 0 { Self.fail("No initial display confirmation.") }
        }
        guard let view = window.contentView as? FixationView else { Self.fail("No target view.") }
        do { try renderer.prepare(view: view.surface) { [self] in advance() } } catch {
            Self.fail(error.localizedDescription)
        }
    }

    private func advance() {
        let index = transitions
        if index == 9 {
            window.orderOut(nil)
            print("PASS")
            exit(0)
        }
        let target = FixationTarget(
            index: index / 2, x: 0.5, y: 0.5, orientation: Orientation.allCases[max(0, (index - 1) / 2)])
        let start = hostSeconds()
        DispatchQueue.main.asyncAfter(deadline: .now() + TargetTiming.limit) { [self] in
            if transitions == index { Self.fail("No presentation callback.") }
        }
        do {
            let symbol = index.isMultiple(of: 2) ? nil : FixationSymbol(target: target, directional: true)
            guard let view = window.contentView as? FixationView else { Self.fail("No target view.") }
            try renderer.present(symbol, view: view.surface, inset: 0) { [self] time in
                let timing = TargetTiming(
                    requestedSeconds: start, presentedSeconds: time, confirmedSeconds: hostSeconds())
                guard index == transitions, time > last, timing.valid(after: start) else {
                    Self.fail("Invalid display time: \(timing)")
                }
                print("transition \(index), request to display ms \((time - start) * 1000)")
                last = time
                transitions += 1
                let pause = index < 2 ? 1.5 : 0.15
                DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [self] in advance() }
            }
        } catch { Self.fail(error.localizedDescription) }
    }

    private static func fail(_ message: String) -> Never {
        print("FAIL: \(message)")
        exit(1)
    }
}
