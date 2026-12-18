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
        let warning = problem ?? issue ?? notice.map { "Earlier · " + $0 }
        let title = warning ?? "Recording"
        let fps = state.fps.map { String(format: "%.1f fps", $0) } ?? "Measuring fps"
        let space = state.free.map { String(format: "%.1f GiB free", Double($0) / 1_073_741_824) } ?? "Checking disk"
        let delay = state.arrival == nil ? "—" : String(format: "%.0f ms", state.delay * 1000)
        let queue = state.arrival == nil ? "—" : "\(Int(state.queueFraction * 100))%"
        let elapsed = max(0, Int(now - window.start))
        let left = max(0, Int(ceil(window.deadline - now)))
        let lines = [
            "Step \(step.target.index + 1) of \(plan.steps.count)   ·   \(elapsed) s elapsed   ·   \(left) s left   ·   \(fps)   ·   \(state.frames) frames",
            "Drops \(state.dropped)   ·   Gaps \(state.gaps)   ·   Changes \(state.changes)   ·   Write \(delay)   ·   Queue \(queue)   ·   \(space)",
            eyeLine(state, sample: sample, intentional: intentional, showResult: problem != nil || issue == nil),
        ]
        return Panel(title: title, warning: warning != nil, details: lines.joined(separator: "\n"))
    }

    private func eyeLine(_ state: LiveQualityState, sample: LiveEyeCheck?, intentional: Bool, showResult: Bool)
        -> String
    {
        if !state.checkImages { return "Image checks off · technical checks only" }
        guard let sample else {
            return state.sampledAt == nil ? "Waiting for an image check" : "Image check delayed · no recent result"
        }
        if intentional {
            return "Eye visibility can change during this task · Sampled frames \(state.inspected)"
        }
        let label = showResult ? sample.rawValue + "   ·   " : ""
        return label
            + "Sampled frames \(state.inspected)   ·   Flagged \(state.warnings)   ·   Unavailable \(state.unavailable)"
    }
}
