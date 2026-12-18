import Foundation

/// Never present a panel over a stimulus. Request the same boundary as a manual Space press.
struct QualityPrompt {
    private var acknowledged: String?
    private var acknowledgedImage = false
    private(set) var notice: String?
    private var nextUpdate = 0.0

    mutating func due(at time: Double, entering: Bool) -> Bool {
        guard entering || time >= nextUpdate else { return false }
        nextUpdate = time + 0.25
        return true
    }

    mutating func resume() { notice = nil }

    mutating func requestBreak(
        _ state: LiveQualityState, plan: RecordingScenario, now: Double,
        start: Double, prompting: Bool
    ) -> Bool {
        guard plan.split == "train" else { return false }
        let technical = state.problem(now: now, start: start)
        let image = state.current(at: now)
        let checkEyes = plan.name != .occlusions && plan.name != .eyelids
        let reason = technical ?? (checkEyes && state.streak >= 3 ? image?.rawValue : nil)
        guard let reason else {
            if !acknowledgedImage || image == .clear { acknowledged = nil }
            return false
        }
        guard reason != acknowledged else { return false }
        acknowledgedImage = technical == nil
        acknowledged = reason
        guard !prompting, notice == nil else { return false }
        notice = reason
        return true
    }

    struct Panel {
        let title: String
        let warning: Bool
        let details: String
    }

    func panel(
        _ state: LiveQualityState, window: RecordingWindow, now: Double, plan: RecordingScenario,
        step: ScenarioStep
    ) -> Panel {
        let sample = state.current(at: now)
        let problem = state.problem(now: now, start: window.start)
        let intentional = plan.name == .occlusions || plan.name == .eyelids
        let issue = !intentional && sample != .clear ? sample?.rawValue : nil
        let warning =
            (problem ?? issue).map { AppText.text($0) }
            ?? notice.map { AppText.format("Earlier · %@", AppText.text($0)) }
        let title = warning ?? AppText.text("Recording")
        let fps = state.fps.map { AppText.format("%.1f fps", $0) } ?? AppText.text("Measuring fps")
        let space =
            state.free.map { AppText.format("%.1f GiB free", Double($0) / 1_073_741_824) }
            ?? AppText.text("Checking disk")
        let delay = state.arrival == nil ? "—" : AppText.format("%.0f ms", state.delay * 1000)
        let queue = state.arrival == nil ? "—" : "\(Int(state.queueFraction * 100))%"
        let elapsed = max(0, Int(now - window.start))
        let left = max(0, Int(ceil(window.deadline - now)))
        let lines = [
            AppText.format(
                "Step %lld of %lld   ·   %lld s elapsed   ·   %lld s left   ·   %@   ·   %lld frames",
                step.target.index + 1, plan.steps.count, elapsed, left, fps, state.frames),
            AppText.format(
                "Drops %lld   ·   Gaps %lld   ·   Changes %lld   ·   Write %@   ·   Queue %@   ·   %@", state.dropped,
                state.gaps, state.changes, delay, queue, space),
            eyeLine(state, sample: sample, intentional: intentional, showResult: problem != nil || issue == nil),
        ]
        return Panel(title: title, warning: warning != nil, details: lines.joined(separator: "\n"))
    }

    private func eyeLine(_ state: LiveQualityState, sample: LiveEyeCheck?, intentional: Bool, showResult: Bool)
        -> String
    {
        if !state.checkImages { return AppText.text("Image checks off · technical checks only") }
        guard let sample else {
            return AppText.text(
                state.sampledAt == nil ? "Waiting for an image check" : "Image check delayed · no recent result")
        }
        if intentional {
            return AppText.format("Eye visibility can change during this task · Sampled frames %lld", state.inspected)
        }
        let label = showResult ? AppText.text(sample.rawValue) + "   ·   " : ""
        let light = state.brightness.map { AppText.format(" · Scene %lld/255", Int($0)) } ?? ""
        return label
            + AppText.format(
                "Sampled frames %lld   ·   Flagged %lld   ·   Unavailable %lld", state.inspected, state.warnings,
                state.unavailable) + light
    }
}
