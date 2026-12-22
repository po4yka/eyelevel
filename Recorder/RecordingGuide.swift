import SwiftUI

/// Only visible between tasks. The example is fixed and never reveals a target direction.
struct RecordingGuide: View {
    struct Prompt {
        let step: ScenarioStep
        let scenario: String
        let blocks: Int
        let steps: Int
        let recording: Bool
        let canRest: Bool
        let quality: QualityPrompt.Panel?
        let reminder: Bool

        var position: String {
            AppText.format("Step %lld of %lld", step.target.index + 1, steps)
        }
    }

    var prompt: Prompt?
    private let mint = InterfaceStyle.highlight
    private let secondary = Color(white: 0.79)
    private let ink = Color(red: 0.04, green: 0.09, blue: 0.15)

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 660 || proxy.size.width < 720
            card(compact: compact)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .environment(\.colorScheme, .dark)
    }

    private func card(compact: Bool) -> some View {
        let spacing: CGFloat = compact ? 12 : 21
        return VStack(spacing: spacing) {
            if let prompt {
                header(prompt)
                if prompt.reminder {
                    Label(
                        AppText.text("No answer in time. Use the arrow keys for each target."), systemImage: "clock"
                    )
                    .font(.system(size: compact ? 14 : 16, weight: .semibold))
                    .foregroundStyle(.yellow)
                }
                instruction(prompt.step, compact: compact)
                if let panel = prompt.quality { diagnostics(panel, compact: compact) }
                Divider().overlay(.white.opacity(0.15))
                shortcuts(prompt, compact: compact)
            } else {
                Image(systemName: "cursorarrow.click.2").font(.system(size: 40)).foregroundStyle(mint)
                Text(AppText.text("Click this window to use the keyboard.")).font(.title2.bold())
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 20 : 36)
        .padding(.vertical, compact ? 16 : 28)
        .frame(maxWidth: 740)
        .background(
            LinearGradient(
                colors: [Color(red: 0.09, green: 0.17, blue: 0.23), ink],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.15)))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
        .padding(12)
    }

    private func header(_ info: Prompt) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Circle().fill(info.recording ? Color.red : mint).frame(width: 9, height: 9)
                Text(AppText.text(info.recording ? "Recording" : "Rehearsal without a camera"))
                    .fontWeight(.semibold)
                Spacer()
                Text(info.scenario).foregroundStyle(secondary)
                if info.blocks > 1 {
                    Text(AppText.format("Block %lld of %lld", info.step.block, info.blocks)).foregroundStyle(secondary)
                }
                if info.blocks == 1 || info.blocks != info.steps {
                    Text(info.position).bold().monospacedDigit()
                }
            }.font(.system(size: 14))
            GeometryReader { bounds in
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(mint)
                    .frame(width: bounds.size.width * CGFloat(info.step.target.index + 1) / CGFloat(info.steps))
            }.frame(height: 4).accessibilityHidden(true)
        }
    }

    private func instruction(_ step: ScenarioStep, compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 14) {
            if step.task == .fixate {
                example(compact: compact)
            } else {
                Image(systemName: taskIcon(step.task)).font(.system(size: compact ? 34 : 50)).foregroundStyle(mint)
                    .accessibilityHidden(true)
            }
            Text(AppText.text(step.task.instruction))
                .font(.system(size: compact ? 23 : 30, weight: .semibold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
            if step.task == .fixate {
                Text(
                    AppText.format(
                        "Look at the arrow for half a second. Answer within %lld seconds.", Int(FixationPlan.timeout))
                )
                .font(.system(size: compact ? 15 : 18))
            }
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle")
                Text(AppText.text(step.pose.instruction))
                if step.seconds > 0 {
                    Image(systemName: "timer").padding(.leading, 12)
                    Text(AppText.format("%lld seconds", step.seconds))
                }
            }.font(.system(size: compact ? 14 : 16, weight: .medium)).foregroundStyle(secondary)
        }
    }

    private func example(compact: Bool) -> some View {
        let unit: CGFloat = compact ? 28 : 39
        return HStack(spacing: unit * 0.65) {
            VStack(spacing: 7) {
                ZStack {
                    Circle().fill(ink)
                    Circle().fill(mint).frame(width: unit * 1.8)
                    Circle().fill(ink).frame(width: unit * 1.5)
                    Circle().fill(.white).frame(width: unit * 1.3)
                    Image(systemName: "arrow.right").font(.system(size: unit * 0.85, weight: .bold)).foregroundStyle(
                        ink)
                }.frame(width: unit * 2, height: unit * 2)
                Text(AppText.text("On screen"))
            }
            HStack(spacing: 6) {
                ForEach(0..<5) { index in
                    Circle().fill(mint.opacity(0.3 + Double(index) * 0.15)).frame(width: 4, height: 4)
                }
            }.offset(y: -10)
            VStack(spacing: 7) {
                VStack(spacing: 4) {
                    arrowKey("up", unit: unit)
                    HStack(spacing: 4) {
                        arrowKey("left", unit: unit)
                        arrowKey("down", unit: unit)
                        arrowKey("right", unit: unit, selected: true)
                    }
                }
                Text(AppText.text("On keyboard"))
            }
        }
        .font(.system(size: compact ? 12 : 14, weight: .medium))
        .foregroundStyle(secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppText.text("For a right arrow, press the right arrow key."))
    }

    private func arrowKey(_ direction: String, unit: CGFloat, selected: Bool = false) -> some View {
        Image(systemName: "arrow." + direction)
            .font(.system(size: unit * 0.54, weight: .semibold))
            .foregroundStyle(selected ? ink : .white)
            .frame(width: unit * 1.15, height: unit - 2)
            .background(selected ? mint : .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.23)))
    }

    private func taskIcon(_ task: ScenarioStep.Task) -> String {
        switch task {
        case .camera: "camera"
        case .speak: "waveform"
        case .open, .blink, .squint, .free, .fixate: "eye"
        case .cup: "cup.and.saucer"
        case .microphone: "mic"
        case .hand, .hair: "hand.raised"
        }
    }

    private func diagnostics(_ panel: QualityPrompt.Panel, compact: Bool) -> some View {
        VStack(spacing: 5) {
            if panel.warning {
                Label(panel.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.yellow)
            }
            Text(panel.details)
                .font(.system(size: compact ? 12 : 14).monospacedDigit())
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 6 : 10)
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }

    private func shortcuts(_ info: Prompt, compact: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: compact ? 16 : 26) {
                shortcut(AppText.text("Space"), info.step.target.index == 0 ? "Begin" : "Continue", primary: true)
                if info.canRest { shortcut("P", "Rest") }
                shortcut("Esc", "End session")
            }.font(.system(size: compact ? 14 : 16, weight: .medium))
            Text(
                AppText.text(
                    info.recording
                        ? "Space pauses the instructions. Recording continues."
                        : "Press Space during a step to pause after it.")
            )
            .font(.system(size: compact ? 12 : 14)).foregroundStyle(secondary)
        }
    }

    private func shortcut(_ key: String, _ action: String, primary: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(key).bold().foregroundStyle(primary ? ink : .white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(primary ? mint : .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            Text(AppText.text(action))
        }
    }
}
