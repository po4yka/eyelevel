import SwiftUI

struct RecordedGazeMap: View {
    let session: String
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
        GazeMapPanel(samples: slice, display: display, events: events, session: session)
    }
}

struct GazeMapPanel: View {
    let session: String?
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

    init(samples: ArraySlice<GazeTrace.Sample>, display: [Int], events: [GazeEvent], session: String? = nil) {
        self.session = session
        self.samples = samples
        self.display = display
        self.events = events
        _layout = AppStorage(wrappedValue: Data(), GazeArea.layoutKey(display))
    }

    private typealias Mode = GazePlot.Mode
    @State private var mode = Mode.both
    @State private var eye = GazeTrace.Eye.binocular
    @State private var radius = 0.025

    var body: some View {
        HStack {
            Picker("Map", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.pickerStyle(.segmented).labelsHidden()
            Picker("Eye", selection: $eye) {
                ForEach(GazeTrace.Eye.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.labelsHidden().fixedSize()
        }
        Toggle("Areas of interest (AOI)", isOn: $showAreas)
        if showAreas { AreaEditor(areas: areas, selection: $selection) }
        let trace = GazeTrace(samples, eye: eye)
        if let session {
            ReportExport(label: "Export gaze map…") {
                let plot = GazePlot(trace: trace, eye: eye, mode: mode, radius: radius, aspect: aspect)
                return ReportBook.map(
                    plot, session: session, samples: samples,
                    events: events, areas: showAreas ? areas.wrappedValue : [])
            }
        }
        GazePlot(trace: trace, eye: eye, mode: mode, radius: radius, aspect: aspect, asynchronous: true)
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

}
