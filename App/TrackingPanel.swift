import SwiftUI

struct TrackingPanel: View {
    let report: TrackingReport

    var body: some View {
        HStack {
            Text(report.phase.rawValue.capitalized).bold()
            if let reason = report.reason { Text(reason.rawValue.capitalized).foregroundStyle(.orange) }
            if report.vision { Text("Vision") }
            if let support = report.support, let quality = report.quality {
                Text(String(format: "%d points   Q %.2f", support, quality))
            }
            if let offset = report.offset { Text(String(format: "Offset %.2f px", offset)) }
            if let index = report.referenceIndex, let drift = report.drift {
                Text(String(format: "Frame %d   Drift %.1f%%", index, drift * 100))
            }
            Spacer()
            Text("Predicted").foregroundStyle(.orange)
            Text("Measured").foregroundStyle(.green)
        }.font(.callout).monospacedDigit()
    }

    static func draw(_ report: TrackingReport, in context: GraphicsContext, scale: CGFloat) {
        marks(report.predicted, in: context, scale: scale, color: .orange)
        marks(report.measured, in: context, scale: scale, color: .green)
    }

    static func marks(_ points: [ImagePoint]?, in context: GraphicsContext, scale: CGFloat, color: Color) {
        for point in points ?? [] {
            let radius = (color == .orange ? 8.0 : 4.0) / scale
            let box = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            context.stroke(Path(ellipseIn: box), with: .color(color), lineWidth: 2 / scale)
        }
    }
}

struct TrackingCropMarks: View {
    let report: TrackingReport

    var body: some View {
        Canvas { context, size in
            let region = NormalizedRegion.eyes
            let scale = min(size.width / Double(region.width), size.height / Double(region.height))
            guard scale > 0 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -region.center.x, y: -region.center.y)
            let half = ImagePoint(region.separation / 2, 0)
            TrackingPanel.marks(
                [region.center - half, region.center + half], in: context, scale: scale, color: .orange)
            TrackingPanel.marks(report.crop, in: context, scale: scale, color: .green)
        }.allowsHitTesting(false)
    }
}
