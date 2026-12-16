import SwiftUI

struct IrisPanel: View {
    let frame: IrisFrame
    let source: CGImage
    let label: PlayerLabel?

    var body: some View {
        HStack {
            detail("Right", frame.right, right: true)
            Spacer()
            Text(frame.phase.rawValue.capitalized)
            Spacer()
            detail("Left", frame.left, right: false)
        }
        .font(.callout).monospacedDigit()
        .help(
            "Green shows measured centers and fitted radii. Cyan shows auxiliary labels. Quality measures edge support."
        )
    }

    private func detail(_ name: String, _ mark: IrisMark, right: Bool) -> some View {
        HStack(spacing: 12) {
            if let region = mark.region {
                preview(region, right: right)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).bold()
                if let center = mark.center, let radius = mark.radius, let fit = mark.reading.fit {
                    Text(String(format: "(%.1f, %.1f) px", center.x, center.y))
                    Text(String(format: "r %.1f px   Q %.2f", radius, fit.quality))
                    Text(String(format: "u %+.3f   v %+.3f", fit.u, fit.v)).foregroundStyle(.secondary)
                } else {
                    Text(mark.reading.state.rawValue.capitalized).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func preview(_ region: CGRect, right: Bool) -> some View {
        Canvas { context, size in
            let scale = size.width / region.width
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -region.minX, y: -region.minY)
            let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            context.draw(Image(decorative: source, scale: 1), in: bounds)
            if let eye = label?.eyes.first(where: { $0.right == right }), let target = eye.center {
                let r = eye.radius
                let circle = CGRect(x: target.x - r, y: target.y - r, width: 2 * r, height: 2 * r)
                context.stroke(Path(ellipseIn: circle), with: .color(.cyan), lineWidth: 1.5 / scale)
            }
            Self.draw(frame, in: context, scale: scale)
        }
        .frame(width: 135, height: 90)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityLabel(right ? "Right eye" : "Left eye")
    }

    static func draw(_ frame: IrisFrame, in context: GraphicsContext, scale: CGFloat) {
        for mark in [frame.right, frame.left] {
            guard let p = mark.center, let r = mark.radius else { continue }
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            context.stroke(Path(ellipseIn: rect), with: .color(.green), lineWidth: 1.5 / scale)
            var cross = Path()
            cross.move(to: CGPoint(x: p.x - r * 0.4, y: p.y))
            cross.addLine(to: CGPoint(x: p.x + r * 0.4, y: p.y))
            cross.move(to: CGPoint(x: p.x, y: p.y - r * 0.4))
            cross.addLine(to: CGPoint(x: p.x, y: p.y + r * 0.4))
            context.stroke(cross, with: .color(.green), lineWidth: 1 / scale)
        }
    }
}
