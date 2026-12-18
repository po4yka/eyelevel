import SwiftUI

enum PlayerLayout: String, CaseIterable {
    case both = "Both"
    case display = "Display"
    case camera = "Camera"
}

struct ScreenPlayback: View {
    let model: PlayerModel
    let timeline: PlayerTimeline
    let accuracy: AccuracyReport?
    let report: URL?
    @Binding var layout: PlayerLayout
    @State private var message: String?

    var body: some View {
        HStack {
            Label("Synchronized", systemImage: "display").foregroundStyle(.secondary)
            if model.mode == .source {
                Picker("View", selection: $layout) {
                    ForEach(PlayerLayout.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
                }.pickerStyle(.segmented).fixedSize()
            }
            Spacer()
            if model.gaze == nil {
                Text(message ?? "Open a personal report in Gaze… to add eye movements.")
                    .foregroundStyle(.secondary)
            }
        }.controlSize(.small)
            .task(id: [timeline.id, accuracy?.id, model.mode == .source ? timeline.id : nil]) {
                guard model.gaze == nil, model.mode == .source else { return }
                message = nil
                do {
                    let input: AccuracyReport
                    if let report {
                        guard case .accuracy(let value) = try await WorkspaceReport.read(report) else {
                            throw LocalFailure("Choose an Accuracy report.")
                        }
                        input = value
                    } else if let accuracy,
                        accuracy.studyInputs.contains(where: { UUID(uuidString: $0.session) == timeline.sessionID })
                    {
                        input = accuracy
                    } else if let stream = model.url, let id = timeline.sessionID,
                        let saved = try await ScreenReport.lookup(stream: stream, session: id)
                    {
                        input = saved
                    } else {
                        return
                    }
                    let track = try await PlayerGaze.load(input, timeline: timeline, screen: nil)
                    try Task.checkCancellation()
                    if model.gaze == nil && model.mode == .source { model.attach(track) }
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
    }
}
