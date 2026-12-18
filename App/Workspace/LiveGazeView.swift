import SwiftUI

struct GazeSmoothingPicker: View {
    @Binding var mode: GazeStabilizer.Mode

    var body: some View {
        Picker("Gaze smoothing", selection: $mode) {
            ForEach(GazeStabilizer.Mode.allCases, id: \.self) { Text(LocalizedStringKey($0.title)).tag($0) }
        }.pickerStyle(.segmented)
            .help(
                "Balanced follows motion quickly. Steady reduces small movements more. Off shows the calibrated estimate."
            )
    }
}

struct LiveGazeView: View {
    let model: AppModel
    let workspace: Workspace
    @State private var publish = false

    private var calibration: GazeCalibration { workspace.calibration }
    private var fit: LibrarySession? { workspace.library.rows.first { $0.id == calibration.fitURL } }

    var body: some View {
        @Bindable var monitor = model.gaze
        Section("Live gaze") {
            GazeSmoothingPicker(mode: $monitor.mode)
            if monitor.mode == .steady {
                Text("Steady reduces jitter during fixation. Small shifts can take longer to appear.").foregroundStyle(
                    .secondary)
            }
            if let run = model.gaze.run {
                LabeledContent(
                    "Head motion", value: AppText.text(run.plan.profile.head == nil ? "Fixed head" : "Compensated"))
                if !run.plan.candidates.isEmpty {
                    LabeledContent(
                        "Active calibration", value: monitor.reading?.activeMap ?? AppText.text("Matching lighting…"))
                }
                LiveGazeMap(monitor: model.gaze, display: run.plan.display)
                Text(
                    run.publish
                        ? "Video is published. Gaze stays local." : "Local tracking only. No video is published.")
            } else if model.startingGaze {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(AppText.text(model.streamStatus))
                    Spacer()
                    Button("Cancel") {
                        calibration.cancel()
                        model.closeGaze()
                    }
                }
            } else {
                setup
            }
        }
    }

    @ViewBuilder private var setup: some View {
        GazeSetupPicker(calibration: workspace.calibration, library: workspace.library, draft: workspace.wizard.setup)
            .disabled(model.isRunning || model.isChanging || calibration.busy || workspace.wizard.busy)
            .onChange(of: workspace.library.loading, initial: true) {
                if !workspace.library.loading { calibration.synchronize(workspace.library.rows) }
            }
        let personal = calibration.saved?.info.instrument == false && fit != nil
        if personal, let fit {
            LabeledContent("Personal profile", value: fit.day)
            Text(fit.gazeSetup).foregroundStyle(.secondary)
            if !calibration.adaptive.isEmpty {
                Text(AppText.format("Compatible maps: %lld", calibration.adaptive.count))
            }
            if fit.camera != CameraModeKey.key(model.cameraID) {
                if let camera = model.cameras.first(where: { CameraModeKey.key($0.id) == fit.camera }) {
                    Button("Select \(camera.name)") { model.cameraID = camera.id }
                        .disabled(model.isChanging || model.isRunning)
                } else {
                    Text("Connect the camera used for calibration.")
                }
            }
            if calibration.training == nil { Text("Select the trusted Training folder in calibration.") }
        } else {
            Text("Choose a personal gaze profile or calibrate both eyes to see where you look on the main display.")
        }
        Button(personal ? "Review or change profile…" : "Set up gaze calibration…") {
            if calibration.instrument {
                calibration.instrument = false
                calibration.reset()
            }
            workspace.destination = .accuracy
            calibration.presented = true
        }.disabled(calibration.busy || model.isChanging || workspace.wizard.busy)
        if personal, let fit {
            Text(
                calibration.saved?.info.head == nil
                    ? "Keep your head fixed. Use a Head movement recording to enable motion compensation."
                    : "Head motion compensation is on. Keep the original camera zoom and stay within the calibrated range."
            )
            .foregroundStyle(.secondary)
            Toggle("Also publish video to the virtual camera", isOn: $publish)
            if model.isRunning { Text("Stop the stream before you start tracking.") }
            Button("Start tracking", systemImage: "scope") {
                model.startGaze(calibration, fit: fit, publish: publish)
            }.buttonStyle(.borderedProminent)
                .disabled(
                    model.isRunning || model.isChanging || workspace.wizard.busy || workspace.library.loading
                        || calibration.busy || calibration.training == nil
                        || fit.camera != CameraModeKey.key(model.cameraID))
        }
    }
}

private struct LiveGazeMap: View {
    let monitor: LiveGazeMonitor
    let display: TargetSession
    @State private var compare = false
    private var sample: LiveGazeReading? { monitor.reading }

    var body: some View {
        if monitor.mode != .off {
            Toggle("Show original midpoint · cross", isOn: $compare)
        }
        LiveGazeActivity(monitor: monitor)
        DisclosureGroup("Recent gaze map · up to 10 s") {
            GazeMapPanel(
                samples: monitor.trail[...], display: [display.widthPixels, display.heightPixels],
                events: monitor.trailEvents)
        }
        LabeledContent(display.displayName, value: AppText.text(sample?.state ?? "Waiting for a fresh estimate"))
        Canvas { context, size in
            background(&context, size: size)
            if compare && monitor.mode != .off, let initial = monitor.original?.paired,
                (0...1).contains(initial.x), (0...1).contains(initial.y)
            {
                let x = initial.x * size.width
                let y = initial.y * size.height
                var cross = Path()
                cross.move(to: CGPoint(x: x - 9, y: y))
                cross.addLine(to: CGPoint(x: x + 9, y: y))
                cross.move(to: CGPoint(x: x, y: y - 9))
                cross.addLine(to: CGPoint(x: x, y: y + 9))
                context.stroke(cross, with: .color(.pink), lineWidth: 2)
            }
            if let sample {
                for (point, color, radius) in [
                    (sample.right.point, Color.orange, 5.0), (sample.left.point, .cyan, 7.0),
                    (sample.paired, .white, 12.0),
                ] {
                    guard let point, (0...1).contains(point.x), (0...1).contains(point.y) else { continue }
                    let box = CGRect(x: point.x * size.width, y: point.y * size.height, width: 0, height: 0)
                        .insetBy(dx: -radius, dy: -radius)
                    context.stroke(color == .cyan ? Path(box) : Path(ellipseIn: box), with: .color(color), lineWidth: 2)
                }
            }
        }
        .aspectRatio(CGFloat(display.widthPixels) / CGFloat(display.heightPixels), contentMode: .fit)
        .frame(maxHeight: 310).clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        LabeledContent("Both eyes · ring", value: coordinates(sample?.paired))
        if compare && monitor.mode != .off {
            LabeledContent("Original midpoint", value: coordinates(monitor.original?.paired))
        }
        eye("Right · circle", sample?.right, .orange)
        eye("Left · square", sample?.left, .cyan)
        LabeledContent(
            "Paired / processed", value: "\(monitor.paired) / \(monitor.processed) · \(monitor.skipped) skipped")
        LabeledContent(
            "Analysis rate · capture to estimate",
            value: (monitor.rate.map { String(format: "%.1f fps", $0) } ?? "—") + " · "
                + (sample.map { String(format: "%.0f ms", $0.latencyMS) } ?? "—"))
        Text("Coordinates start at the top left. Eye fit describes iris detection. Check accuracy on a separate day.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func background(_ context: inout GraphicsContext, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        context.fill(Path(bounds), with: .color(.black.opacity(0.87)))
        var grid = Path()
        for fraction in [0.25, 0.5, 0.75] {
            let x = size.width * fraction
            let y = size.height * fraction
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(grid, with: .color(.white.opacity(0.2)))
    }

    private func eye(_ title: String, _ eye: LiveGazeReading.Eye?, _ color: Color) -> some View {
        let fit = eye?.quality.map { String(format: " · fit %.2f", $0) } ?? ""
        return LabeledContent {
            Text((eye?.point == nil ? eye?.state.rawValue ?? "—" : coordinates(eye?.point)) + fit)
        } label: {
            Text(LocalizedStringKey(title)).foregroundStyle(color)
        }
    }

    private func coordinates(_ point: CGPoint?) -> String {
        guard let point else { return "—" }
        return String(
            format: "%.0f, %.0f px", point.x * CGFloat(display.widthPixels), point.y * CGFloat(display.heightPixels))
    }
}
