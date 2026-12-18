import SwiftUI

struct RecordedGazeMap: View {
    let samples: [GazeTrace.Sample]
    let display: [Int]
    let events: [GazeEvent]
    let event: GazeEvent?
    private enum RangeMode { case full, window, selected }
    @State private var range = RangeMode.full
    @State private var cursor = 0.0

    private var segment: ArraySlice<GazeTrace.Sample> {
        if range == .selected, let event { return samples[event.first...event.last] }
        guard range == .window else { return samples[...] }
        let end = min(Int(cursor), samples.count - 1)
        var start = end
        while start > 0 && samples[end].time - samples[start - 1].time <= 5 { start -= 1 }
        return samples[start...end]
    }

    var body: some View {
        Picker("Interval", selection: $range) {
            Text("Full session").tag(RangeMode.full)
            Text("Trailing 5 s").tag(RangeMode.window)
            if event != nil { Text("Selected movement").tag(RangeMode.selected) }
        }.pickerStyle(.segmented)
        let slice = segment
        if range == .window && samples.count > 1 {
            Slider(value: $cursor, in: 0...Double(samples.count - 1), step: 1) { Text("End frame") }
        }
        if let start = slice.first, let end = slice.last {
            Text(
                String(
                    format: "%.3f – %.3f s · frames %d – %d", start.time, end.time, slice.startIndex, slice.endIndex - 1
                )
            )
            .font(.caption).monospacedDigit()
        }
        GazeMapPanel(samples: slice, display: display, events: events)
    }
}

struct GazeMapPanel: View {
    let samples: ArraySlice<GazeTrace.Sample>
    let display: [Int]
    let events: [GazeEvent]
    private var aspect: Double { Double(display[0]) / Double(display[1]) }
    @AppStorage private var layout: Data
    @State private var showAreas = false
    @State private var selection: UUID?
    private var areas: Binding<[GazeArea]> {
        Binding(
            get: { GazeArea.load(layout) },
            set: { value in
                if let data = try? JSONEncoder().encode(value) { layout = data }
            })
    }

    init(samples: ArraySlice<GazeTrace.Sample>, display: [Int], events: [GazeEvent]) {
        self.samples = samples
        self.display = display
        self.events = events
        _layout = AppStorage(wrappedValue: Data(), "areas.\(display[0])x\(display[1])")
    }

    private enum Mode: String, CaseIterable {
        case heat = "Heat"
        case path = "Path"
        case both = "Overlay"
    }
    @State private var mode = Mode.both
    @State private var eye = GazeTrace.Eye.binocular
    @State private var radius = 0.025

    var body: some View {
        HStack {
            Picker("Map", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            Picker("Eye", selection: $eye) {
                ForEach(GazeTrace.Eye.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden().fixedSize()
        }
        Toggle("Areas of interest (AOI)", isOn: $showAreas)
        if showAreas { AreaEditor(areas: areas, selection: $selection) }
        let trace = GazeTrace(samples, eye: eye)
        Canvas(rendersAsynchronously: true) { [mode, radius, aspect] context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(Color(red: 0.05, green: 0.09, blue: 0.165)))
            if mode != .path, let image = GazeHeat(trace, aspect: aspect, radius: radius).image() {
                context.draw(Image(decorative: image, scale: 1), in: bounds)
            }
            for fraction in [0.25, 0.5, 0.75] {
                var grid = Path()
                grid.move(to: CGPoint(x: size.width * fraction, y: 0))
                grid.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                grid.move(to: CGPoint(x: 0, y: size.height * fraction))
                grid.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                context.stroke(grid, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
            }
            if mode != .heat { Self.draw(trace, in: &context, size: size) }
        }
        .overlay {
            if showAreas { AreaOverlay(areas: areas, selection: $selection) }
        }
        .aspectRatio(aspect, contentMode: .fit).frame(maxHeight: 280)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            if trace.vertices.isEmpty || (mode == .heat && trace.seconds == 0) {
                Text("No usable interval on screen").foregroundStyle(.white).allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Gaze map, \(eye.rawValue), \(mode.rawValue)")
        if showAreas, !areas.wrappedValue.isEmpty {
            AreaResults(
                areas: areas.wrappedValue, trace: trace, samples: samples, events: events, eye: eye, display: display)
        }
        if mode != .path {
            HStack {
                Text("0")
                LinearGradient(
                    colors: GazeHeat.palette.map { Color(red: $0.x / 255, green: $0.y / 255, blue: $0.z / 255) },
                    startPoint: .leading, endPoint: .trailing
                ).frame(height: 7).clipShape(Capsule())
                Text("Local peak")
                Slider(value: $radius, in: 0.01...0.04, step: 0.005) { Text("Radius") }.frame(maxWidth: 170)
                    .help("Gaussian width as a fraction of the display diagonal")
                Text(radius, format: .percent.precision(.fractionLength(1)))
            }.font(.caption)
        }
        if mode != .heat {
            HStack {
                Label("Start", systemImage: "circle")
                LinearGradient(colors: [.cyan, .white, .yellow], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 84, height: 4)
                Label("End", systemImage: "circle.fill")
                Text("Gaps break the path")
            }.font(.caption)
        }
        Text(
            String(
                format: "%.2f s on screen · %d missing · %d off screen · before smoothing",
                trace.seconds, trace.missing, trace.offscreen)
        )
        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }

    private static func draw(_ trace: GazeTrace, in context: inout GraphicsContext, size: CGSize) {
        guard let first = trace.vertices.first, let last = trace.vertices.last else { return }
        func scale(_ vertex: GazeTrace.Vertex) -> CGPoint {
            CGPoint(x: vertex.point.x * size.width, y: vertex.point.y * size.height)
        }
        var previous = scale(first)
        var paths = Array(repeating: Path(), count: 25)
        for vertex in trace.vertices {
            let point = scale(vertex)
            let fraction = (vertex.time - first.time) / max(0.000001, last.time - first.time)
            let i = Int(min(1, max(0, fraction)) * 24)
            paths[i].move(to: vertex.connected ? previous : point)
            paths[i].addLine(to: point)
            previous = point
        }
        for (i, path) in paths.enumerated() where !path.isEmpty {
            let color = Color(red: min(1, Double(i) / 12), green: 1, blue: min(1, Double(24 - i) / 12))
            context.stroke(path, with: .color(.black.opacity(0.65)), style: .init(lineWidth: 4, lineCap: .round))
            context.stroke(path, with: .color(color), style: .init(lineWidth: 2, lineCap: .round))
        }
        let start = Path(ellipseIn: CGRect(origin: scale(first), size: .zero).insetBy(dx: -8, dy: -8))
        let end = Path(ellipseIn: CGRect(origin: scale(last), size: .zero).insetBy(dx: -5, dy: -5))
        context.stroke(start, with: .color(.black), lineWidth: 4)
        context.stroke(start, with: .color(.cyan), lineWidth: 2)
        context.stroke(end, with: .color(.black), lineWidth: 3)
        context.fill(end, with: .color(.yellow))
    }
}
