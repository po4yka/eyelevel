import AppKit

final class FixationView: NSView {
    let surface = NSView()
    let guide = NSTextField(wrappingLabelWithString: "")
    var onPause: (() -> Void)?
    var onSpace: (() -> Void)?

    func install(_ layer: CALayer) {
        wantsLayer = true
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        surface.layer = layer
        surface.wantsLayer = true
        addSubview(surface)
        guide.isHidden = true
        guide.isSelectable = false
        guide.alignment = .center
        guide.font = .systemFont(ofSize: 22, weight: .medium)
        guide.textColor = .white
        guide.backgroundColor = .darkGray
        guide.drawsBackground = true
        addSubview(guide)
    }

    func prompt(_ step: ScenarioStep, plan: RecordingScenario, recording: Bool, panel: QualityPrompt.Panel? = nil) {
        let mode =
            recording
            ? (onPause == nil
                ? "Recording continues during prompts" : "P to stop capture and rest. Space keeps recording.")
            : "Rehearsal without a camera"
        let duration = step.seconds == 0 ? AppText.text("Arrow keys") : AppText.format("%lld seconds", step.seconds)
        guide.stringValue = """

            \(AppText.text(plan.name == .free ? "Free gaze" : plan.name.rawValue.capitalized))   •   \(AppText.format("Block %lld of %lld", step.block, plan.steps.last?.block ?? 0))   •   \(duration)

            \(AppText.text(step.pose.instruction))
            \(AppText.text(step.task.instruction))

            \(AppText.text("Space to start or pause after a step   •   Esc to stop"))
            \(AppText.text(mode))

            """
        if recording, let panel { addQuality(panel) }
        let width = min(800, bounds.width - 32)
        guide.preferredMaxLayoutWidth = width
        let height =
            guide.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: bounds.height)).height ?? 300
        guide.frame = NSRect(
            x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: ceil(height))
        guide.isHidden = false
    }

    private func addQuality(_ panel: QualityPrompt.Panel) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let content = NSMutableAttributedString(
            string: guide.stringValue,
            attributes: [
                .font: NSFont.systemFont(ofSize: bounds.height < 560 ? 18 : 22, weight: .medium),
                .foregroundColor: NSColor.white, .paragraphStyle: style,
            ])
        content.append(
            NSAttributedString(
                string: "\n" + panel.title + "\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
                    .foregroundColor: panel.warning ? NSColor.systemYellow : NSColor.white, .paragraphStyle: style,
                ]))
        content.append(
            NSAttributedString(
                string: panel.details + "\n",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular),
                    .foregroundColor: NSColor.white, .paragraphStyle: style,
                ]))
        guide.attributedStringValue = content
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
        // The event has the time of the press since the start of the system. The handler can run later.
        onKey?(key, hostSeconds() - (ProcessInfo.processInfo.systemUptime - event.timestamp))
    }
}
