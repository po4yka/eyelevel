import SwiftUI

final class FixationView: NSView {
    let surface = NSView()
    let guide = NSHostingView(rootView: RecordingGuide())
    var onPause: (() -> Void)?
    var onSpace: (() -> Void)?
    private var needsFocus = false

    func setFocusPrompt(_ show: Bool) {
        guard needsFocus != show else { return }
        needsFocus = show
        if show { guide.rootView = RecordingGuide() }
        guide.isHidden = !show
    }

    func install(_ layer: CALayer) {
        wantsLayer = true
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        surface.layer = layer
        surface.wantsLayer = true
        addSubview(surface)
        guide.isHidden = true
        guide.sizingOptions = []
        guide.frame = bounds
        guide.autoresizingMask = [.width, .height]
        addSubview(guide)
    }

    func prompt(
        _ step: ScenarioStep, plan: RecordingScenario, recording: Bool,
        panel: QualityPrompt.Panel? = nil, reminder: Bool = false
    ) {
        let title = AppText.text(plan.name == .free ? "Free gaze" : plan.name.rawValue.capitalized)
        guide.rootView = RecordingGuide(
            prompt: .init(
                step: step, scenario: title, blocks: plan.steps.last?.block ?? 1, steps: plan.steps.count,
                recording: recording, canRest: recording && onPause != nil, quality: recording ? panel : nil,
                reminder: reminder))
        guide.isHidden = false
    }

    var onKey: ((Orientation?, Double) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 35, !event.isARepeat, let onPause {
            onPause()
            return
        }
        if event.keyCode == 49, !event.isARepeat {
            onSpace?()
            return
        }
        // The key codes of the arrow keys and of Escape. Each other key has no effect.
        let keys: [UInt16: Orientation?] = [123: .left, 124: .right, 125: .down, 126: .up, 53: nil]
        // A key that the user holds is one answer.
        guard !event.isARepeat, let key = keys[event.keyCode] else { return }
        guard let key else {
            onKey?(nil, hostSeconds())
            return
        }
        if let time = TargetTiming.keyTime(event.timestamp) { onKey?(key, time) }
    }
}
