import SwiftUI

struct PreviewView: View {
    let wizard: RecordingWizard
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let frame = wizard.frame {
                    checks(frame)
                    HStack(spacing: 16) {
                        picture(frame)
                        VStack(spacing: 12) {
                            eye("Right eye", frame.right)
                            eye("Left eye", frame.left)
                        }.frame(width: 210)
                    }
                } else {
                    ProgressView("Checking storage, camera and image…").padding()
                }
            }.padding().frame(maxWidth: 1000)
        }
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            if confirm {
                Text(wizard.setup.recordScreen ? "Record your face and the entire main display?" : "Record your face?")
                    .bold()
                Text(
                    "\(wizard.setup.plan.name.title) · \(wizard.setup.plan.split) · up to \(wizard.setup.seconds) s. Space keeps recording. P stops all capture for a rest. Esc finishes."
                )
                Text(
                    wizard.setup.sources.isEmpty
                        ? "No audio" : wizard.setup.sources.map(\.title).joined(separator: " + "))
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

    private var ready: Bool { wizard.frame != nil && wizard.frame?.blocker == nil }

    private func picture(_ frame: PreviewFrame) -> some View {
        Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
            .overlay {
                Canvas { context, size in
                    let transform = CGAffineTransform(
                        scaleX: size.width / CGFloat(frame.image.width), y: size.height / CGFloat(frame.image.height))
                    for eye in [frame.right, frame.left].compactMap({ $0 }) {
                        context.stroke(Path(eye.box.applying(transform)), with: .color(.cyan), lineWidth: 2)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 12)).frame(maxHeight: 300)
    }

    private func eye(_ label: String, _ eye: PreviewEye?) -> some View {
        VStack(alignment: .leading) {
            Text(label).bold()
            if let eye {
                HStack {
                    Image(decorative: eye.crop, scale: 1).resizable().scaledToFit().frame(width: 96)
                    Text("\(Int(eye.width)) px · \(eye.quality.iris?.rawValue ?? "Unknown")")
                }
                Text(eye.advice ?? "Contrast and detail OK").foregroundStyle(.secondary)
            } else {
                Text("Eye not located")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func checks(_ frame: PreviewFrame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                frame.blocker ?? (frame.needsReview ? "Review eye quality before recording" : "Ready to record"),
                systemImage: frame.blocker == nil && !frame.needsReview
                    ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            ).bold().foregroundStyle(
                frame.blocker != nil ? Color.red : frame.needsReview ? Color.orange : Color.primary)
            Text(frame.head?.description ?? "Head pose unavailable")
            if let advice = frame.head?.advice(for: .level, relativeTo: nil) {
                Text(advice + " Confirm camera placement for an angled view.").foregroundStyle(.orange)
            }
            if let exposure = frame.exposure { Text(exposure).font(.caption) }
            if frame.uneven { Text("Uneven lighting. Balance the light on both sides of your face.") }
            Text(
                "Faces: \(frame.faces) · \(frame.cadence.fps.map { String(format: "%.1f fps", $0) } ?? "Checking rate") · Drops or gaps: \(frame.cadence.drops)"
            )
            Text("Video effects: " + CameraCapture.names(of: frame.effects))
            Text("Preview only. No frames saved.").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
