import CoreMedia
import SwiftUI
import UniformTypeIdentifiers

struct VideoExportButton: View {
    let model: PlayerModel
    let options: GazeOptions
    @State private var video: GazeVideo?

    var body: some View {
        Button("Export video…", systemImage: "square.and.arrow.up") { video = model.videoSource() }
            .disabled(model.frame == nil || model.scanProgress != nil)
            .sheet(item: $video) { VideoExportView(video: $0, player: options, url: model.url) }
    }
}

struct VideoExportView: View {
    let video: GazeVideo
    let url: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var options: GazeVideo.Options
    @State private var position: Double
    @State private var image: CGImage?
    private struct Preview: Equatable {
        let options: GazeVideo.Options
        let index: Int
    }
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var count = 0
    @State private var saved: URL?

    init(video: GazeVideo, player: GazeOptions, url: URL?) {
        self.video = video
        self.url = url
        _position = State(initialValue: Double(video.current.index))
        let sources = video.timeline.metadata?.audio?.map(\.source) ?? []
        let gain: Float = sources.count > 1 ? 0.5 : 1
        let levels = SoundLevels(
            system: sources.contains(.system) ? gain : 0,
            microphone: sources.contains(.microphone) ? gain : 0)
        _options = State(
            initialValue: GazeVideo.Options(
                eye: player.eye, path: player.path,
                fixations: player.fixations, history: player.duration,
                clip: video.selection.count < video.timeline.times.count, sound: levels))
    }

    private var range: ClosedRange<Int> { video.range(options) }
    private var index: Int { min(range.upperBound, max(range.lowerBound, Int(position))) }
    private var duration: Double { (video.end(range) - video.timeline.times[range.lowerBound]).seconds }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(video.gaze == nil ? "Export video" : "Export gaze video").font(.title2.bold())
                Spacer()
                Text(options.sound.audible ? "MP4 · H.264 · AAC stereo" : "MP4 · H.264 · No audio").foregroundStyle(
                    .secondary)
            }
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if error == nil {
                    ProgressView()
                }
            }
            .frame(height: video.timeline.metadata?.audio == nil ? 284 : 232).clipShape(.rect(cornerRadius: 8))
            .accessibilityLabel("Preview of frame \(index)")
            timeline
            controls.disabled(work != nil || saved != nil)
            Divider()
            footer
        }
        .padding(20).frame(width: 688)
        .interactiveDismissDisabled(work != nil)
        .onDisappear { work?.cancel() }
        .task(id: Preview(options: options, index: index)) { await preview() }
    }

    private var timeline: some View {
        HStack {
            Text("Preview · frame \(index)")
            let size = VideoDrawing(video: video, options: options).size
            Text("· \(Int(size.width)) × \(Int(size.height))")
            if range.count > 1 {
                Slider(
                    value: Binding(get: { Double(index) }, set: { position = $0 }),
                    in: Double(range.lowerBound)...Double(range.upperBound), step: 1
                )
                .accessibilityLabel("Preview frame").disabled(work != nil || saved != nil)
            } else {
                Spacer()
            }
            Text("\(range.count) frames · \(duration, specifier: "%.3f") s")
        }.font(.caption.monospacedDigit())
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Range", selection: $options.clip) {
                    Text("Full video").tag(false)
                    Text("A–B · \(video.selection.lowerBound)–\(video.selection.upperBound)").tag(true)
                }.pickerStyle(.segmented)
                if video.gaze != nil {
                    Picker("Eye", selection: $options.eye) {
                        ForEach(GazeTrace.Eye.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
                    }.fixedSize()
                }
            }
            if video.gaze != nil { gazeControls }
            if let tracks = video.timeline.metadata?.audio {
                HStack(spacing: 18) {
                    ForEach(tracks, id: \.source) { track in
                        SoundControl(
                            source: track.source,
                            gain: track.source == .system ? $options.sound.system : $options.sound.microphone)
                    }
                }
            }
            privacy
        }
    }

    @ViewBuilder private var gazeControls: some View {
        HStack {
            Toggle("Cursor", isOn: $options.cursor)
            Toggle("Path", isOn: $options.path)
            Toggle("Fixations", isOn: $options.fixations)
            Toggle("Heat map", isOn: $options.heat)
            Spacer()
            Picker("History", selection: $options.history) {
                ForEach([0.5, 1, 2, 5], id: \.self) { Text(String(format: "%g s", $0)) }
            }.fixedSize()
        }
        if options.heat {
            HStack {
                Slider(value: $options.opacity, in: 0.1...1, step: 0.05) {
                    Text("Opacity \(Int((options.opacity * 100).rounded()))%")
                }
                Slider(value: $options.radius, in: 0.005...0.05, step: 0.005) {
                    Text("Radius \(options.radius * 100, specifier: "%.1f")%")
                }
            }
        }
    }

    private var privacy: some View {
        HStack {
            if video.gaze?.screen == nil { Toggle("Include camera", isOn: $options.camera) }
            Spacer()
            Text(
                options.camera
                    ? "Includes face video."
                    : video.hasDisplay
                        ? "Includes the recorded display."
                        : video.gaze == nil ? "Select the camera to export." : "Gaze map only."
            )
            .foregroundStyle(.secondary)
            Text("Save in local data/.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var footer: some View {
        if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        HStack {
            if let saved {
                Text(saved.lastPathComponent).lineLimit(1)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if let work {
                ProgressView(value: Double(count), total: Double(range.count))
                Text("\(count) / \(range.count)").monospacedDigit()
                Button("Cancel export") { work.cancel() }.keyboardShortcut(.cancelAction)
            } else {
                if video.gaze != nil && !options.visible { Text("Select at least one layer.") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save MP4…", action: choose).keyboardShortcut(.defaultAction)
                    .disabled(!video.ready(options) || image == nil)
            }
        }
    }

    private func preview() async {
        image = nil
        error = nil
        do {
            try await Task.sleep(for: .milliseconds(75))
            let result = try await video.preview(options, index: index)
            if !Task.isCancelled { image = result }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func choose() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "Eyelevel-gaze-\(range.lowerBound)-\(range.upperBound).mp4"
        panel.message = AppText.text("Choose a new file in a local data folder. Existing files are protected.")
        if var root = url {
            while root.pathComponents.count > 1 && root.lastPathComponent != "data" { root.deleteLastPathComponent() }
            if root.lastPathComponent == "data" { panel.directoryURL = root }
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        error = nil
        count = 0
        work = Task {
            defer { work = nil }
            do {
                try await video.save(options, to: destination) { value in
                    await MainActor.run { count = value }
                }
                saved = destination
            } catch {
                self.error = Task.isCancelled ? "Export cancelled." : error.localizedDescription
            }
        }
    }
}

private struct SoundControl: View {
    let source: SoundSource
    @Binding var gain: Float
    @State private var previous: Float = 1

    var body: some View {
        HStack {
            Toggle(
                source.title,
                isOn: Binding(
                    get: { gain > 0 },
                    set: { on in
                        if !on { previous = gain }
                        gain = on ? previous : 0
                    }))
            Slider(value: $gain, in: 0...1, step: 0.05).accessibilityLabel("\(source.title) volume")
            Text("\(Int((gain * 100).rounded()))%").monospacedDigit().frame(width: 46, alignment: .trailing)
        }
    }
}
