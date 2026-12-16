import SwiftUI

struct ReliabilityPanel: View {
    let report: ReliabilityReport

    private var color: Color {
        switch report.verdict {
        case .reliable: .green
        case .review: .orange
        case .unreliable: .red
        }
    }

    private func label(_ code: String) -> String {
        code.reduce(into: "") { text, character in
            if character.isUppercase { text.append(" ") }
            text += character.lowercased()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(report.verdict.rawValue.capitalized).bold().padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color.opacity(0.2), in: Capsule())
                Text((report.faults + report.warnings).map { label($0.rawValue) }.joined(separator: " · "))
                Spacer()
                Text("Lids  \(report.blink.rawValue)")
                if let value = report.disagreement {
                    Text(String(format: "Anchor difference %.1f%%", value * 100))
                }
            }
            if let right = report.right, let left = report.left {
                HStack {
                    eye("Right", right)
                    eye("Left", left)
                }
            }
        }.font(.callout).monospacedDigit().textSelection(.enabled)
    }

    private func eye(_ name: String, _ eye: EyeReliability) -> some View {
        let issues = (eye.faults + eye.warnings).map { label($0.rawValue) }.joined(separator: " · ")
        let values =
            eye.signal.map {
                String(format: "   Luma %.0f   Contrast %.1f   Detail %.1f", $0.mean, $0.contrast, $0.detail)
            } ?? ""
        return Text("\(name) · \(eye.iris?.rawValue ?? "not measured")\(values)   \(issues)")
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
