import SwiftUI
import UniformTypeIdentifiers

struct PlayerView: View {
    @AppStorage(AppText.languageKey) private var language = "system"
    @Bindable var model: PlayerModel
    var accuracy: AccuracyReport?
    @State private var layout = PlayerLayout.both
    @State private var gazeOptions = GazeOptions()
    @State private var setupGaze = false
    @State private var gazeFile: URL?
    @State private var initialReport: URL?
    @State private var pair = DetectorPair.iris
    @State private var split = false
    @State private var labels = true
    @State private var inspecting = true
    @State private var jump = ""
    @State private var zoom: CGFloat = 1
    @State private var focus = UnitPoint.center

    var body: some View {
        VStack(spacing: 8) {
            header
            screenControls
            exportControls
            if model.mode == .detectors { comparisonControls }
            if model.mode.normalizes { normalizationControls }
            HStack(spacing: 10) {
                display
                if inspecting, let timeline = model.timeline {
                    PlayerInspector(model: model, timeline: timeline, pair: pair).frame(width: 268)
                }
            }.frame(minHeight: 160)
            if let message = model.error {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
            }
            if let timeline = model.timeline {
                diagnostics(timeline)
                readout(timeline)
                if let count = model.scanProgress {
                    HStack {
                        ProgressView(value: Double(count), total: Double(model.scanTotal))
                        Text("Analyzing \(count) / \(model.scanTotal)")
                        Button("Cancel", action: model.cancelScan)
                    }
                }
                PlayerEventBar(model: model, timeline: timeline, pair: pair).id(model.url).disabled(
                    model.scanProgress != nil)
                controls(timeline).disabled(model.scanProgress != nil)
            }
        }
        .padding()
        .frame(minWidth: 820, minHeight: 480)
        .onChange(of: model.url) { old, _ in
            if old != nil { initialReport = nil }
            layout = .both
            zoom = 1
            focus = .center
            jump = ""
            gazeFile = nil
        }
        .onChange(of: model.frame != nil) { _, available in
            if available, let initialReport, model.timeline?.metadata?.screen == nil {
                gazeFile = initialReport
                self.initialReport = nil
                setupGaze = true
            }
        }
        .onChange(of: model.gaze?.session) { gazeOptions.enabled = true }
        .sheet(isPresented: $setupGaze) {
            if let timeline = model.timeline {
                PlayerGazeSetup(model: model, timeline: timeline, current: accuracy, source: $gazeFile)
                    .id(timeline.id)
            }
        }
        .onDisappear { model.close() }
        .onAppear {
            if model.url == nil, let flag = CommandLine.arguments.firstIndex(of: "--player"),
                let path = CommandLine.arguments.dropFirst(flag + 1).first, !path.hasPrefix("-")
            {
                if CommandLine.arguments.contains("--compare-detectors") { model.select(.detectors) }
                if let i = CommandLine.arguments.firstIndex(of: "--gaze-report"),
                    let report = CommandLine.arguments.dropFirst(i + 1).first
                {
                    initialReport = URL(fileURLWithPath: report)
                }
                model.open(URL(fileURLWithPath: path))
            }
        }
    }

    @ViewBuilder private var exportControls: some View {
        if let gaze = model.gaze {
            GazeControls(model: model, gaze: gaze, options: $gazeOptions)
        } else if let audio = model.timeline?.metadata?.audio, model.mode == .source {
            HStack {
                Label(audio.map { $0.source.title }.joined(separator: " + "), systemImage: "waveform")
                Text("Audio available for export").foregroundStyle(.secondary)
                Spacer()
                VideoExportButton(model: model, options: gazeOptions)
            }.controlSize(.small)
        }
    }

    @ViewBuilder private var screenControls: some View {
        if let timeline = model.timeline, timeline.metadata?.screen != nil {
            ScreenPlayback(model: model, timeline: timeline, accuracy: accuracy, report: initialReport, layout: $layout)
        }
    }

    private var display: some View {
        ZStack {
            Color.black
            if let frame = model.frame {
                pictures(frame)
            } else if model.url == nil {
                ContentUnavailableView(
                    "Open a movie or a recording stream", systemImage: "film",
                    description: Text("Local playback uses no camera.")
                )
                .environment(\.colorScheme, .dark)
            } else if model.error == nil {
                ProgressView().controlSize(.large)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
    }

    @ViewBuilder
    private func diagnostics(_ timeline: PlayerTimeline) -> some View {
        if let report = model.frame?.reliability { ReliabilityPanel(report: report) }
        if let report = model.frame?.tracking { TrackingPanel(report: report) }
        if let frame = model.frame, let irises = frame.irises {
            IrisPanel(
                frame: irises, source: frame.source,
                label: labels && !timeline.labels.isEmpty ? timeline.labels[frame.index] : nil)
        }
        if model.mode == .blinks && model.scanProgress == nil { BlinkPanel(model: model, timeline: timeline) }
    }

    private var normalizationControls: some View {
        HStack {
            Toggle(
                "Stabilize",
                isOn: Binding(
                    get: { model.settings.stabilize },
                    set: { enabled in
                        model.configure(.init(stabilize: enabled, profile: model.settings.profile))
                    }))
            Button("Lens profile…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.json]
                if panel.runModal() == .OK, let url = panel.url {
                    model.configure(.init(stabilize: model.settings.stabilize, profile: url))
                }
            }
            if let profile = model.settings.profile {
                Button("Clear") { model.configure(.init(stabilize: model.settings.stabilize)) }
                Text(profile.lastPathComponent).lineLimit(1).truncationMode(.middle)
            } else {
                Text("Estimated lens").foregroundStyle(.secondary)
            }
            Spacer()
            if let report = model.frame?.alignment {
                Text(report.details).monospacedDigit().font(.callout)
            }
        }
    }

    private var header: some View {
        HStack {
            Button("Open…", systemImage: "folder") {
                if let url = choose(movie: true) { model.open(url) }
            }.keyboardShortcut("o")
            Button("Gaze…", systemImage: "scope") {
                if model.playing { model.toggle() }
                setupGaze = true
            }.disabled(model.frame == nil || model.scanProgress != nil)
            Text(model.url?.lastPathComponent ?? AppText.text("Local Player", language: language)).lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Picker("Algorithm", selection: Binding(get: { model.mode }, set: select)) {
                ForEach(PlayerMode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.fixedSize()
            Picker("Zoom", selection: $zoom) {
                ForEach([CGFloat(1), 2, 4, 8], id: \.self) { Text("\(Int($0))×") }
            }.fixedSize().help("Click an image to set the zoom anchor.")
            Button(model.reference == nil ? "Pin" : "Unpin", systemImage: "pin") {
                model.pin()
            }.disabled(model.reference == nil && (model.frame == nil || model.mode != .source)).help(
                "Compare with a fixed source frame in Source mode.")
            Toggle("Inspector", systemImage: "sidebar.right", isOn: $inspecting).toggleStyle(.button).labelStyle(
                .iconOnly)
            Toggle("Labels", isOn: $labels).disabled(model.timeline?.labels.isEmpty != false || model.mode == .metal)
        }
    }

    private func select(_ mode: PlayerMode) {
        if mode == .proxy {
            if let url = choose(movie: false) { model.select(mode, directory: url) }
        } else {
            model.select(mode)
        }
    }

    private func choose(movie: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = movie
        panel.message = movie ? "Select a movie or one Eyelevel stream folder." : "Select the compiled proxy folder."
        if movie { panel.allowedContentTypes = [.movie, .folder] }
        return panel.runModal() == .OK ? panel.url : nil
    }

}

extension PlayerView {
    private func sourcePane(_ frame: PlayerFrame) -> some View {
        let label =
            labels && model.timeline?.labels.isEmpty == false ? model.timeline?.labels[frame.index] : nil
        return image(
            frame.source,
            title: model.mode == .vision ? AppText.format("Vision · %lld eyes", frame.eyes.count) : "Source",
            overlayFrame: model.mode == .source && frame.display == nil ? frame.index : nil
        )
        .overlay { PlayerMarks(frame: frame, label: label) }
        .modifier(PlayerZoom(zoom: zoom, focus: $focus))
        .overlay(alignment: .topTrailing) {
            if model.mode == .source, let gaze = model.gaze, !gaze.onDisplay, gazeOptions.enabled {
                GazeOverlay(gaze: gaze, frame: frame.index, options: gazeOptions)
            }
        }
    }

    private func pictures(_ frame: PlayerFrame) -> some View {
        HStack(spacing: 2) {
            if let display = frame.display, model.mode == .source {
                if layout != .camera {
                    image(display, title: "Display", overlayFrame: frame.index)
                        .modifier(PlayerZoom(zoom: zoom, focus: $focus))
                }
                if layout != .display { sourcePane(frame) }
            } else if let sample = frame.comparison {
                comparison(frame, sample, split ? .first : .both)
                if split { comparison(frame, sample, .second) }
            } else if model.mode != .metal {
                sourcePane(frame)
            }
            if let reference = model.reference, model.mode == .source {
                image(reference.source, title: AppText.format("Pinned · frame %lld", reference.index))
                    .modifier(PlayerZoom(zoom: zoom, focus: $focus))
            } else if let output = frame.output {
                let title = model.mode == .proxy ? "Untrained proxy" : "Metal · crop and composite"
                image(output, title: frame.alignment?.title ?? title)
                    .overlay {
                        if let report = frame.tracking { TrackingCropMarks(report: report) }
                    }
                    .modifier(PlayerZoom(zoom: zoom, focus: $focus))
            } else if let reason = frame.unavailable {
                Text(reason).foregroundStyle(.white).frame(maxWidth: .infinity)
            }
        }
    }

    private func comparison(_ frame: PlayerFrame, _ sample: DetectorSample, _ layer: DetectorMarks.Layer) -> some View {
        let label = labels && model.timeline?.labels.isEmpty == false ? model.timeline?.labels[frame.index] : nil
        let title =
            layer == .both
            ? "+ " + pair.first + "   ○ " + pair.second : (layer == .first ? "+ " + pair.first : "○ " + pair.second)
        return image(frame.source, title: title)
            .overlay { PlayerMarks(frame: frame, label: label) }
            .overlay { DetectorMarks(sample: sample, source: frame.source, pair: pair, layer: layer) }
            .modifier(PlayerZoom(zoom: zoom, focus: $focus))
    }

    private func image(_ picture: CGImage, title: String, overlayFrame: Int? = nil) -> some View {
        Image(decorative: picture, scale: 1).resizable().scaledToFit()
            .overlay {
                if let overlayFrame, let gaze = model.gaze, gaze.onDisplay, gazeOptions.enabled {
                    GazeOverlay(gaze: gaze, frame: overlayFrame, options: gazeOptions)
                }
            }
            .overlay(alignment: .topLeading) {
                Text(AppText.text(title)).font(.caption).padding(5).foregroundStyle(.white).background(
                    .black.opacity(0.65))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func readout(_ timeline: PlayerTimeline) -> some View {
        HStack {
            TextField("Frame", text: $jump).frame(width: 66).onSubmit {
                if let number = Int(jump) { model.seek(number) }
                jump = ""
            }.disabled(model.scanProgress != nil)
            Text("Frame \(model.index) / \(timeline.times.count - 1)")
            Text(
                AppText.format(
                    "%.3f / %.3f s", timeline.elapsed(model.index), timeline.elapsed(timeline.times.count - 1)))
            if timeline.gaps.contains(model.index) { Text("Gap").foregroundStyle(.orange) }
            if !timeline.labels.isEmpty {
                Text("Label · \(timeline.labels[model.index].direction)").foregroundStyle(.cyan)
            }
            Spacer()
            if let frame = model.frame {
                Text(AppText.format("Decode %.1f ms   Process %.1f ms", frame.decodeMS, frame.processMS))
            }
        }.monospacedDigit().font(.callout)
    }

    private func controls(_ timeline: PlayerTimeline) -> some View {
        @Bindable var player = model
        let detected = model.mode == .blinks
        let before =
            detected
            ? model.track?.events.last { $0.onset < model.index }?.onset
            : timeline.blinks.last { $0 < model.index }
        let after =
            detected
            ? model.track?.events.first { $0.onset > model.index }?.onset
            : timeline.blinks.first { $0 > model.index }
        return HStack {
            Button("Previous", systemImage: "backward.frame") { model.seek(model.index - 1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(model.playing ? "Pause" : "Play", systemImage: model.playing ? "pause.fill" : "play.fill") {
                model.toggle()
            }.keyboardShortcut(.space, modifiers: [])
            Button("Next", systemImage: "forward.frame") { model.seek(model.index + 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Picker("Speed", selection: $player.speed) {
                ForEach([0.25, 0.5, 1, 2], id: \.self) { Text("\($0.formatted())×") }
            }.labelsHidden().fixedSize()
            Spacer()
            Button("Previous blink") { if let before { model.seek(before) } }.disabled(before == nil)
            Button("Next blink") { if let after { model.seek(after) } }.disabled(after == nil)
            Spacer()
            Button("A  \(model.lower)") {
                model.lower = model.index
                model.upper = max(model.index, model.upper)
            }
            Button("B  \(model.upper)") {
                model.upper = model.index
                model.lower = min(model.index, model.lower)
            }
            Toggle("Loop", isOn: $player.loop)
        }
    }
}

extension PlayerView {
    private var comparisonControls: some View {
        HStack {
            Picker("Compare", selection: $pair) {
                ForEach(DetectorPair.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.pickerStyle(.segmented).fixedSize().labelsHidden()
            Text("+  " + pair.first)
            Text("○  " + pair.second)
            Spacer()
            Toggle("Side by side", isOn: $split)
            Button("Scan A–B") {
                inspecting = true
                model.scanDetectors()
            }.disabled(model.timeline == nil || model.scanProgress != nil)
                .help("Start both pairs at A. Inspect results through B, including both endpoints.")
        }
    }

}
