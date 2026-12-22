import SwiftUI

struct PlayerInspector: View {
    let model: PlayerModel
    let timeline: PlayerTimeline
    let pair: DetectorPair

    private var index: Int { model.index }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.mode == .detectors { DetectorPanel(model: model, pair: pair) }
                Text("Frame \(index)").font(.title2.bold())
                let pts = timeline.times[index]
                field("Time", String(format: "%.4f s", timeline.elapsed(index)))
                field("PTS", "\(pts.value) / \(pts.timescale)")
                if index > 0 {
                    field("Interval", milliseconds(timeline.elapsed(index) - timeline.elapsed(index - 1)))
                }
                if timeline.gaps.contains(index) {
                    Label("Discontinuity", systemImage: "bolt.slash").foregroundStyle(.orange)
                }
                if let frame = model.frame {
                    field("Image", "\(frame.source.width) × \(frame.source.height)")
                    if let entry = frame.entry { capture(entry) }
                }
                if !timeline.targets.isEmpty {
                    Divider()
                    if let visit = timeline.visit(at: index) {
                        target(visit)
                    } else {
                        Text("Between tasks").foregroundStyle(.secondary)
                    }
                }
                Divider()
                assessment
                Divider()
                identity
            }.font(.callout).monospacedDigit().padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func capture(_ entry: StoredFrame) -> some View {
        if timeline.metadata?.hostClock == true {
            field("Callback delay", milliseconds(entry.hostSeconds - timeline.times[index].seconds))
        }
        let effects = entry.effects.filter(\.value).keys.sorted()
        if !entry.effects.isEmpty { field("Effects", effects.isEmpty ? "Off" : effects.joined(separator: ", ")) }
    }

    @ViewBuilder private func target(_ item: PlayerVisit) -> some View {
        Text("Step \(item.visit.sourceIndex + 1) · \(item.step?.task.rawValue.capitalized ?? "Fixate")").font(.headline)
        Text(phase(item)).fontWeight(.semibold)
        if let step = item.step { field("Pose", step.pose.rawValue) }
        if item.step?.task.showsTarget != false {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.8))
                    Circle().stroke(.white, lineWidth: 2).background(Circle().fill(.teal))
                        .frame(width: 10, height: 10)
                        .position(x: geometry.size.width * item.target.x, y: geometry.size.height * item.target.y)
                }
            }.frame(height: 120).accessibilityHidden(true)
            field("Target", String(format: "X %.1f%%  Y %.1f%%", item.target.x * 100, item.target.y * 100))
        }
        if item.step?.task == .fixate || item.step == nil {
            field("Gap / answer", "\(item.target.orientation.rawValue) / \(item.answer?.rawValue ?? "—")")
        }
        field("Outcome", item.visit.outcome.label)
        field("Display delay", milliseconds(item.displayDelay))
        field("From onset", milliseconds(timeline.times[index].seconds - item.start))
        field("Step length", milliseconds(item.stop - item.start))
        HStack {
            Button("Loop step") { model.repeatRange(item.range) }
            if !item.eligible.isEmpty && timeline.captureUsable {
                Button("Loop usable") { model.repeatRange(item.eligible) }
            }
        }.disabled(model.scanProgress != nil)
    }

    private func phase(_ item: PlayerVisit) -> String {
        if !timeline.captureUsable { return "Capture failed continuity checks" }
        if !item.visit.outcome.accepted { return "Excluded interval" }
        if item.eligible.contains(index) {
            return item.step?.task == .fixate || item.step == nil ? "Candidate fixation" : "Timed interval"
        }
        return "Settling"
    }

    @ViewBuilder private var assessment: some View {
        Text("Sequential scan").font(.headline)
        if let quality = model.quality {
            let sample = quality.samples[index]
            field("Decision", sample.verdict.rawValue.capitalized)
            field("Lids", sample.blink.rawValue)
            if !sample.issues.isEmpty {
                Text(sample.issues.map(\.rawValue).joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Text("\(quality.unreliable) unreliable · \(quality.review) for review")
        } else {
            Text("Check tracking and eye quality in playback order. A single seek can give a different result.")
                .foregroundStyle(.secondary)
        }
        Button(model.quality == nil ? "Scan quality" : "Rescan quality", action: model.scanQuality)
            .disabled(model.scanProgress != nil)
    }

    @ViewBuilder private var identity: some View {
        Text("Source").font(.headline)
        if let url = model.url { Text(url.lastPathComponent).help(url.path) }
        if let id = timeline.sessionID { Text(id.uuidString).textSelection(.enabled).font(.caption) }
        if let metadata = timeline.metadata {
            field("Camera", String(metadata.mode.cameraKey.prefix(12)))
            field("Lighting", metadata.lighting ?? "Unknown")
            field("Lens profile", metadata.profile == nil ? "Absent" : "Recorded")
        }
        field("Gaps", String(timeline.gapIndices.count))
        if timeline.sessionID != nil { field("Dropped", String(timeline.dropCount)) }
    }

    private func field(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value).textSelection(.enabled)
    }

    private func milliseconds(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1000) }
}
