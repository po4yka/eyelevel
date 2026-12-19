import SwiftUI

struct PreviewView: View {
    let wizard: RecordingWizard
    @State private var confirm = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let now = hostSeconds()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let frame = wizard.frame {
                            if frame.fresh(at: now) {
                                status(frame)
                                PositionView(
                                    frame: frame, setup: wizard.setup, reference: wizard.reference,
                                    pin: wizard.pinPosition, reset: wizard.clearPosition)
                                HStack(alignment: .top) {
                                    eye("Right eye", frame.right)
                                    eye("Left eye", frame.left)
                                }
                                checks(frame)
                            } else {
                                Label(
                                    "Preview paused. Wait for a fresh frame or restart preview.",
                                    systemImage: "pause.circle")
                            }
                        } else {
                            ProgressView("Checking storage, camera and image…").padding()
                        }
                    }.padding().frame(maxWidth: 1000)
                }
                footer(ready: wizard.frame?.canStart(at: now) == true)
            }
        }
    }

    @ViewBuilder private func footer(ready: Bool) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            if confirm {
                Text(wizard.setup.recordScreen ? "Record your face and the entire main display?" : "Record your face?")
                    .bold()
                Text(
                    "\(wizard.setup.plan.name.title) · \(AppText.text(wizard.setup.plan.split)) · up to \(wizard.setup.seconds) s. Space keeps recording. P stops all capture for a rest. Esc finishes."
                )
                Text(
                    wizard.setup.sources.isEmpty
                        ? AppText.text("No audio")
                        : wizard.setup.sources.map { AppText.text($0.title) }.joined(separator: " + "))
                Text(
                    wizard.setup.plan.split == "train"
                        ? "Live quality checks appear between steps. A warning can pause tasks while capture continues."
                        : "Press Space to review recording quality after a step. Capture continues."
                )
                .font(.caption)
                Text("\(wizard.setup.root?.path ?? "")/gaze").foregroundStyle(.secondary)
            }
            HStack {
                Button("Stop preview", action: wizard.leave)
                Spacer()
                if confirm {
                    Button("Start recording", action: wizard.confirm)
                        .buttonStyle(.borderedProminent).disabled(!ready)
                    Button("Cancel") { confirm = false }
                } else {
                    Button("Review recording…") { confirm = true }
                        .buttonStyle(.borderedProminent).disabled(!ready)
                }
            }
        }.padding()
    }

    private func eye(_ label: String, _ eye: PreviewEye?) -> some View {
        VStack(alignment: .leading) {
            Text(AppText.text(label)).bold()
            if let eye {
                HStack {
                    Image(decorative: eye.crop, scale: 1).resizable().scaledToFit().frame(width: 96)
                    Text("\(Int(eye.width)) px · \(AppText.text(eye.quality.iris?.rawValue ?? "Unknown"))")
                }
                Text(AppText.text(eye.advice ?? "Contrast and detail OK")).foregroundStyle(.secondary)
            } else {
                Text("Eye not located")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ frame: PreviewFrame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                AppText.text(
                    frame.blocker
                        ?? (frame.needsReview ? "Review eye quality before recording" : "Camera checks passed")),
                systemImage: frame.blocker == nil && !frame.needsReview
                    ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            ).bold().foregroundStyle(
                frame.blocker != nil ? Color.red : frame.needsReview ? Color.orange : Color.primary)
            if frame.uneven { Text("Uneven lighting. Check both eyes against the planned lighting.") }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func checks(_ frame: PreviewFrame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sample = frame.lighting {
                LightingView(sample: sample)
                if let goal = wizard.recommendedBrightness, let face = sample.values[.face] {
                    Text(
                        AppText.format(
                            "Recommended face brightness %.0f/255 · Current difference %+.0f", goal, face - goal)
                    )
                    .monospacedDigit()
                }
            } else {
                Text("Lighting summary unavailable.")
            }
            Text(
                "Faces: \(frame.faces) · \(frame.cadence.fps.map { String(format: "%.1f fps", $0) } ?? "Checking rate") · Drops or gaps: \(frame.cadence.drops)"
            )
            Text("Video effects: " + CameraCapture.names(of: frame.effects))
            Text("Preview only. No frames saved.").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
