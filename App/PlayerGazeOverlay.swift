import SwiftUI

struct GazeOptions {
    var enabled = true
    var path = true
    var fixations = true
    var eye = GazeTrace.Eye.binocular
    var duration = 2.0
    var large = false
}

struct GazeControls: View {
    let model: PlayerModel
    let gaze: PlayerGaze
    @Binding var options: GazeOptions
    @State private var video: GazeVideo?

    var body: some View {
        HStack {
            if model.mode == .source {
                Toggle("Gaze", isOn: $options.enabled)
                Picker("Eye", selection: $options.eye) {
                    ForEach(GazeTrace.Eye.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().fixedSize()
                Toggle("Path", isOn: $options.path)
                Toggle("Fixations", isOn: $options.fixations)
                Picker("History", selection: $options.duration) {
                    ForEach([0.5, 1, 2, 5], id: \.self) { Text(String(format: "%g s", $0)) }
                }.fixedSize()
                if !gaze.onDisplay { Toggle("Large inset", isOn: $options.large) }
            } else {
                Button("Show gaze in Source") { model.select(.source) }
            }
            Spacer()
            Text(gaze.screen.map { String(format: "Manual · %+.3f s", $0.offset) } ?? "Frame sync")
                .help(gaze.session).lineLimit(1)
            if model.mode == .source {
                Button("Export video…", systemImage: "square.and.arrow.up") { video = model.videoSource() }
                    .disabled(model.frame == nil)
            }
            Button("Detach gaze", systemImage: "xmark.circle") { model.attach(nil) }.labelStyle(.iconOnly)
        }.controlSize(.small).disabled(model.scanProgress != nil)
            .sheet(item: $video) { VideoExportView(video: $0, player: options, url: model.url) }
    }
}

struct GazeOverlay: View {
    let gaze: PlayerGaze
    let frame: Int
    let options: GazeOptions

    var body: some View {
        let snapshot = gaze.snapshot(frame: frame, eye: options.eye, seconds: options.duration)
        GeometryReader { proxy in
            let scale = !gaze.onDisplay ? (options.large ? 0.78 : 0.44) : 1.0
            let width = min(proxy.size.width, proxy.size.height * gaze.aspect) * scale
            let height = width / gaze.aspect
            ZStack(alignment: .bottomLeading) {
                if !gaze.onDisplay { Color(red: 0.04, green: 0.08, blue: 0.15).opacity(0.93) }
                Canvas { context, size in
                    if let snapshot { draw(snapshot, context: &context, size: size) }
                }
                Text(description(snapshot)).font(.caption.monospacedDigit()).lineLimit(1)
                    .padding(4).foregroundStyle(.white).background(.black.opacity(0.72))
            }
            .frame(width: width, height: height).clipped()
            .overlay { if !gaze.onDisplay { Rectangle().strokeBorder(.white.opacity(0.55)) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: !gaze.onDisplay ? .topTrailing : .center)
        }.allowsHitTesting(false).accessibilityElement(children: .ignore).accessibilityLabel(description(snapshot))
    }

    private func description(_ snapshot: PlayerGaze.Snapshot?) -> String {
        guard let snapshot else { return "No synchronized sample" }
        let prefix = String(format: "Gaze %.3f s · ", snapshot.time)
        if snapshot.points.isEmpty { return prefix + (snapshot.outside ? "Off screen" : "Gaze missing") }
        guard let event = snapshot.active else { return prefix + "Gaze" }
        return prefix + event.kind.rawValue.capitalized + String(format: " · %.0f ms total", event.duration * 1000)
    }

    private func draw(_ snapshot: PlayerGaze.Snapshot, context: inout GraphicsContext, size: CGSize) {
        func position(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        guard let last = snapshot.points.last else { return }
        if options.path {
            var path = Path()
            path.addLines(snapshot.points.map(position))
            context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 4)
            context.stroke(path, with: .color(.cyan), lineWidth: 2)
        }
        if options.fixations {
            for circle in snapshot.circles {
                let radius = min(34, 9 + 18 * sqrt(circle.seconds))
                let rect = CGRect(origin: position(circle.center), size: .zero).insetBy(dx: -radius, dy: -radius)
                let ring = Path(ellipseIn: rect)
                context.fill(ring, with: .color(.mint.opacity(circle.active ? 0.28 : 0.10)))
                context.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 4)
                context.stroke(ring, with: .color(.mint), lineWidth: circle.active ? 3 : 1.5)
            }
        }
        let dot = Path(ellipseIn: CGRect(origin: position(last), size: .zero).insetBy(dx: -5, dy: -5))
        context.stroke(dot, with: .color(.black), lineWidth: 4)
        context.fill(dot, with: .color(snapshot.active?.kind == .saccade ? .pink : .yellow))
    }
}
