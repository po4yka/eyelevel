import SwiftUI

extension GazeEvent {
    fileprivate var title: String { kind == .fixation ? "Fixation" : "Saccade" }
    fileprivate var tint: Color { kind == .fixation ? .teal : .orange }
    fileprivate var elapsed: String { String(format: "%.0f ms", duration * 1000) }
    fileprivate var summary: String {
        if kind == .fixation {
            return String(format: "%.0f, %.0f px · spread %.1f px", center.x, center.y, spread)
        }
        return String(format: "%.1f px · peak %.0f px/s", amplitude, peak)
    }
}

struct LiveGazeActivity: View {
    let monitor: LiveGazeMonitor

    private var status: String {
        switch monitor.activity.phase {
        case .unavailable: "Waiting for both eyes"
        case .acquiring: "Settling"
        case .moving: "Moving"
        case .fixation: "Fixation"
        case .saccade: "Saccade"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Eye movement", value: status + (monitor.activity.event.map { " · " + $0.elapsed } ?? ""))
            HStack {
                Label("\(monitor.fixations) fixations", systemImage: "scope")
                Label("\(monitor.saccades) saccades", systemImage: "arrow.right")
            }.foregroundStyle(.secondary)
            if let last = monitor.lastSaccade {
                Text("Last saccade · \(last.elapsed) · \(last.summary)").font(.caption)
            }
        }.help("Estimates from both eyes before display smoothing. A brief movement needs a landing frame.")
    }
}

struct GazeEventTimeline: View {
    let session: String
    let log: AccuracyReport.EventLog
    let display: [Int]
    @State private var selection = 0

    var body: some View {
        Section("Gaze map") {
            if let samples = log.trace, !samples.isEmpty {
                RecordedGazeMap(
                    session: session, samples: samples, display: display, events: log.items,
                    event: log.items.indices.contains(selection) ? log.items[selection] : nil)
            } else {
                Text("No frame coordinates. Run a new personal evaluation with eye movements to see the map.")
            }
        }
        Section("Detected eye movements") {
            let fixations = log.items.filter { $0.kind == .fixation }.count
            HStack {
                Label("\(fixations) fixations", systemImage: "scope").foregroundStyle(.teal)
                Label("\(log.items.count - fixations) saccades", systemImage: "arrow.right").foregroundStyle(.orange)
                Spacer()
                Text("\(log.paired) / \(log.frames) paired frames")
            }
            if log.items.indices.contains(selection) {
                timeline
                detail(log.items[selection])
            } else {
                Text("No confirmed eye movements in this recording.")
            }
            Text(
                "Estimates use both eyes before smoothing. Gaps include missing or unclassified movement. Target responses do not determine these events."
            )
            .font(.caption).foregroundStyle(.secondary)
        }.monospacedDigit()
    }

    private var plot: some View {
        Canvas { context, size in
            let scale = size.width / log.duration
            for (i, event) in log.items.enumerated() {
                let rect = CGRect(
                    x: event.start * scale, y: event.kind == .fixation ? 5 : 27,
                    width: max(1, event.duration * scale), height: 16)
                let bar = Path(roundedRect: rect, cornerRadius: 2)
                context.fill(bar, with: .color(event.tint))
                if selection == i {
                    context.stroke(Path(rect.insetBy(dx: -1, dy: -2)), with: .color(.primary), lineWidth: 2)
                }
            }
        }
    }

    private var timeline: some View {
        VStack(spacing: 4) {
            plot
                .frame(height: 48)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                .overlay {
                    GeometryReader { area in
                        Color.clear.contentShape(Rectangle()).onTapGesture { point in
                            select(
                                point.x / area.size.width * log.duration,
                                kind: point.y < area.size.height / 2 ? .fixation : .saccade)
                        }
                    }
                }
                .accessibilityLabel("Eye movement timeline")
                .accessibilityValue("Event \(selection + 1) of \(log.items.count)")
                .accessibilityAdjustableAction { direction in
                    selection = min(log.items.count - 1, max(0, selection + (direction == .increment ? 1 : -1)))
                }
            HStack {
                Text("0 s")
                Spacer()
                Text(String(format: "%.2f s", log.duration))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func select(_ time: Double, kind: GazeEvent.Kind) {
        func distance(_ item: GazeEvent) -> Double { max(0, item.start - time, time - item.end) }
        if let i = log.items.indices.lazy.filter({ log.items[$0].kind == kind }).min(by: {
            distance(log.items[$0]) < distance(log.items[$1])
        }) {
            selection = i
        }
    }

    private func detail(_ event: GazeEvent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(event.title) · \(event.elapsed)").bold()
                Spacer()
                Button("Previous event", systemImage: "chevron.left") { selection -= 1 }
                    .disabled(selection == 0).labelStyle(.iconOnly)
                Text("\(selection + 1) / \(log.items.count)")
                Button("Next event", systemImage: "chevron.right") { selection += 1 }
                    .disabled(selection + 1 == log.items.count).labelStyle(.iconOnly)
            }
            Text(String(format: "%.3f–%.3f s", event.start, event.end) + " · Frames \(event.first)–\(event.last)")
            Text(event.summary)
            if event.kind == .saccade {
                Text(
                    String(
                        format: "From %.0f, %.0f to %.0f, %.0f px", event.origin.x, event.origin.y,
                        event.destination.x, event.destination.y))
            }
        }
    }
}
