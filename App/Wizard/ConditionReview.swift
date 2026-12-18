import CoreImage
import SwiftUI
import Vision

/// Keep only numerical observations. An estimate never changes the task outcome or the collection denominator.
struct ConditionSample: Identifiable, Sendable {
    let id: Int
    let pose: ScenarioStep.Pose
    let head: HeadReading?
    let exposure: String?
    let lighting: LightingSample?
    let issue: String?

    init(visit: PlayerVisit, step: ScenarioStep, frame: PreviewFrame) {
        id = visit.visit.sourceIndex
        pose = step.pose
        head = frame.head
        exposure = frame.exposure
        lighting = frame.lighting
        if frame.faces != 1 {
            issue = "Expected one face."
        } else if frame.uneven {
            issue = "Uneven light."
        } else if frame.left == nil || frame.right == nil {
            issue = "Eye detail unavailable."
        } else {
            issue = frame.left?.advice ?? frame.right?.advice
        }
    }

    @concurrent static func inspect(_ report: RecordingReport, stream: URL) async throws -> [Self] {
        guard report.scenario.split != "test", report.usable else { return [] }
        let video = try RecordedVideo(directory: stream)
        guard video.timeline.sessionID == report.sessionID, video.timeline.captureUsable else {
            throw LocalFailure("The recording changed. Verify the session again.")
        }
        let context = CIContext()
        var result = [Self]()
        for target in video.timeline.targets {
            try Task.checkCancellation()
            guard let step = target.step, !target.eligible.isEmpty else { continue }
            let index = target.eligible.lowerBound + target.eligible.count / 2
            let source = try video.image(index)
            guard let image = context.createCGImage(source, from: source.extent) else {
                throw LocalFailure("Cannot inspect a recorded frame.")
            }
            let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
            var analysis = PreviewAnalysis()
            let input = PreviewFrame(
                image: image, faces: faces.count, cadence: PreviewCadence(), effects: [:],
                time: video.timeline.times[index].seconds)
            let frame = analysis.inspect(input, faces: faces)
            result.append(Self(visit: target, step: step, frame: frame))
        }
        return result
    }
}

struct ConditionReview: View {
    let report: RecordingReport
    let stream: URL
    @State private var samples: [ConditionSample]?
    @State private var error: String?

    var body: some View {
        Section("Head pose and image quality") {
            if let error {
                Text(error)
            } else if let samples {
                if samples.isEmpty { Text("No eligible steps to measure.") } else { results(samples) }
            } else {
                ProgressView("Checking recorded frames locally…")
            }
        }.task(id: report.sessionID) {
            samples = nil
            error = nil
            do {
                let result = try await ConditionSample.inspect(report, stream: stream)
                try Task.checkCancellation()
                samples = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func results(_ rows: [ConditionSample]) -> some View {
        let reference = rows.first { $0.pose == .level && $0.head != nil }?.head
        let flagged = rows.count {
            ($0.lighting?.cues.isEmpty == false) || $0.head == nil || $0.issue != nil
                || $0.head?.advice(for: $0.pose, relativeTo: reference) != nil
        }
        return DisclosureGroup("Review \(flagged) of \(rows.count) sampled steps") {
            Text(
                "One frame per accepted step. Check the rotation axis and size. Direction signs depend on camera orientation. Estimates do not change coverage."
            )
            if reference == nil { Text("No level reference. Angles are relative to the camera.") }
            ForEach(rows) { row in
                VStack(alignment: .leading) {
                    Text("Step \(row.id + 1) · \(row.pose.rawValue) · \(row.head?.description ?? "Pose unavailable")")
                    if let sample = row.lighting {
                        LightingView(sample: sample)
                    }
                    if let exposure = row.exposure { Text(exposure).foregroundStyle(.secondary) }
                    if let warning = row.head?.advice(for: row.pose, relativeTo: reference) {
                        Text(warning).foregroundStyle(.orange)
                    }
                    if let issue = row.issue { Text(issue).foregroundStyle(.orange) }
                }
            }
        }
    }
}
