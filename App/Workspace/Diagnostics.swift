import SwiftUI

struct Diagnostics: View {
    let model: AppModel
    var body: some View {
        Form {
            Section("Frames") {
                ForEach(FrameOutcome.allCases, id: \.self) { outcome in
                    LabeledContent(outcome.rawValue, value: "\(model.summary.outcomes[outcome, default: 0])")
                }
            }
            Section("Stage time of the last 900 frames, p50 / p95, ms. Not a measurement") {
                ForEach(model.summary.stages, id: \.name) { stage in
                    LabeledContent(stage.name, value: String(format: "%.2f / %.2f", stage.p50, stage.p95))
                }
            }
        }
        .formStyle(.grouped)

        .monospacedDigit()
    }
}
