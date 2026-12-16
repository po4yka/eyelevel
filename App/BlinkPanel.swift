import SwiftUI

struct BlinkPanel: View {
    let model: PlayerModel
    let timeline: PlayerTimeline

    var body: some View {
        VStack(spacing: 6) {
            if let count = model.scanProgress {
                HStack {
                    ProgressView(value: Double(count), total: Double(timeline.times.count))
                    Text("Analyzing \(count) / \(timeline.times.count)").monospacedDigit()
                    Button("Cancel", action: model.cancelScan)
                }
            } else {
                HStack {
                    Text(model.track?.input.rawValue ?? "Vision · playback")
                    Button("Scan Vision") { model.scan(.vision) }
                    if timeline.hasOpenings {
                        Button("Use stored openings") { model.scan(.measurements) }
                    }
                    Spacer()
                    if let track = model.track {
                        Text("\(track.events.count) detected")
                    }
                    if let reading = model.track?.readings[model.index] ?? model.frame?.blink {
                        Text(reading.phase.rawValue.capitalized).bold()
                        if let closure = reading.closure {
                            Text(String(format: "R %.0f%%   L %.0f%%", closure.right * 100, closure.left * 100))
                        }
                    }
                }.monospacedDigit()
                if let track = model.track { chart(track) }
            }
        }
    }

    @ViewBuilder
    private func chart(_ track: BlinkTrack) -> some View {
        BlinkGraph(track: track, timeline: timeline, index: model.index)
        HStack {
            Text("Right").foregroundStyle(.orange)
            Text("Left").foregroundStyle(.blue)
            Text("Detected").foregroundStyle(.green)
            if !timeline.labels.isEmpty { Text("Auxiliary").foregroundStyle(.cyan) }
            Spacer()
            if let event = track.events.first(where: { ($0.onset...$0.offset).contains(model.index) }) {
                Text("Start \(event.onset)   Peak \(event.peak)   Reopened \(event.offset)")
                Text("\(Int((event.duration * 1000).rounded())) ms")
                Button("Peak") { model.seek(event.peak) }
            }
        }.font(.caption)
    }

}

private struct BlinkGraph: View {
    let track: BlinkTrack
    let timeline: PlayerTimeline
    let index: Int

    var body: some View {
        Canvas { context, size in

            let window = max(0, index - 180)...min(index + 180, track.readings.count - 1)
            func x(_ i: Int) -> CGFloat { size.width * (0.5 + (timeline.elapsed(i) - timeline.elapsed(index)) / 4) }
            var right = Path()
            var left = Path()
            var start = true
            for i in window {
                let position = x(i)
                if !timeline.labels.isEmpty && timeline.labels[i].blink > 0 {
                    context.fill(Path(CGRect(x: position, y: 0, width: 4, height: 4)), with: .color(.cyan))
                }
                if let event = track.readings[i].event {
                    let rect = CGRect(
                        x: x(event.onset), y: 5, width: position - x(event.onset), height: size.height - 5)
                    context.fill(Path(rect), with: .color(.green.opacity(0.3)))
                }
                guard let pair = track.readings[i].closure else {
                    start = true
                    continue
                }
                func add(_ path: inout Path, value: Double) {
                    let point = CGPoint(x: position, y: size.height - 2 - value * (size.height - 9))
                    if start { path.move(to: point) } else { path.addLine(to: point) }
                }
                add(&right, value: pair.right)
                add(&left, value: pair.left)
                start = false
            }
            context.stroke(right, with: .color(.orange), lineWidth: 1.5)
            context.stroke(left, with: .color(.blue), lineWidth: 1.5)
            context.fill(Path(CGRect(x: size.width / 2, y: 0, width: 1, height: size.height)), with: .foreground)
        }.frame(height: 54).background(.quaternary, in: .rect(cornerRadius: 5)).clipped()
            .accessibilityLabel("Eyelid closure over four seconds")
    }
}
