import SwiftUI

struct PlayerZoom: ViewModifier {
    let zoom: CGFloat
    @Binding var focus: UnitPoint

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content.frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(zoom, anchor: focus)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { point in
                    let x = point.x / max(1, geometry.size.width)
                    let y = point.y / max(1, geometry.size.height)
                    focus = UnitPoint(x: focus.x + (x - focus.x) / zoom, y: focus.y + (y - focus.y) / zoom)
                }
        }
    }
}

struct PlayerMarks: View {
    let frame: PlayerFrame
    let label: PlayerLabel?

    var body: some View {
        Canvas { context, size in
            let width = CGFloat(frame.source.width)
            let height = CGFloat(frame.source.height)
            let scale = min(size.width / width, size.height / height)
            context.translateBy(x: (size.width - width * scale) / 2, y: (size.height - height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            for eye in label?.eyes ?? [] {
                context.stroke(Path(eye.box), with: .color(.cyan), lineWidth: 1.5 / scale)
                if let center = eye.center {
                    let r = eye.radius
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                    context.stroke(Path(ellipseIn: rect), with: .color(.cyan), lineWidth: 1.5 / scale)
                }
            }
            if let report = frame.alignment {
                var boundary = Path()
                boundary.addLines(report.outline)
                boundary.closeSubpath()
                context.stroke(boundary, with: .color(.green), lineWidth: 1.5 / scale)
            }
            if let track = frame.tracking { TrackingPanel.draw(track, in: context, scale: scale) }
            if let irises = frame.irises { IrisPanel.draw(irises, in: context, scale: scale) }
            for points in frame.eyes {
                var line = Path()
                line.addLines(points)
                line.closeSubpath()
                context.stroke(line, with: .color(.yellow), lineWidth: 1.5 / scale)
            }
        }.allowsHitTesting(false)
    }
}
