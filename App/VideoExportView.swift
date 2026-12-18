import CoreMedia
import SwiftUI
import UniformTypeIdentifiers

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
        _options = State(
            initialValue: GazeVideo.Options(
                eye: player.eye, path: player.path,
                fixations: player.fixations, history: player.duration,
                clip: video.selection.count < video.timeline.times.count))
    }

    private var range: ClosedRange<Int> { video.range(options) }
    private var index: Int { min(range.upperBound, max(range.lowerBound, Int(position))) }
    private var duration: Double { (video.end(range) - video.timeline.times[range.lowerBound]).seconds }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Export gaze video").font(.title2.bold())
                Spacer()
                Text("MP4 · H.264 · No audio").foregroundStyle(.secondary)
            }
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if error == nil {
                    ProgressView()
                }
            }
            .frame(height: 284).clipShape(.rect(cornerRadius: 8))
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
                Picker("Eye", selection: $options.eye) {
                    ForEach(GazeTrace.Eye.allCases, id: \.self) { Text($0.rawValue) }
                }.fixedSize()
            }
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
            privacy
        }
    }

    private var privacy: some View {
        HStack {
            if video.gaze.screen == nil { Toggle("Include camera", isOn: $options.camera) }
            Spacer()
            Text(
                options.camera
                    ? "Includes face video."
                    : video.gaze.onDisplay ? "Includes the recorded display." : "Gaze map only."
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
                if !options.visible { Text("Select at least one layer.") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save MP4…", action: choose).keyboardShortcut(.defaultAction)
                    .disabled(!options.visible || image == nil)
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
        panel.message = "Choose a new file in a local data folder. Existing files are protected."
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
