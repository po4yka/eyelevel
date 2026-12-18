import SwiftUI

struct PositionView: View {
    let frame: PreviewFrame
    let setup: RecordingSetup
    let reference: PositionGuide.Reference?
    let pin: () -> Void
    let reset: () -> Void
    @State private var showGuide = true

    private var conditions: String {
        [setup.position, setup.lighting, setup.distance.isEmpty ? "" : setup.distance + " mm"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let guide = frame.guide(reference: reference, position: setup.guidePosition)
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(AppText.text(guide.cue.message), systemImage: guide.cue.symbol).font(.headline)
                Spacer()
                Toggle("Guides", isOn: $showGuide)
            }
            if let placement = setup.placement { Text(placement.summary).font(.caption) }
            if !conditions.isEmpty {
                Text("Planned · " + conditions + " · Check distance manually").font(.callout).foregroundStyle(
                    .secondary)
            }
            HStack(alignment: .top, spacing: 14) {
                picture(guide)
                controls(guide).frame(width: 194, alignment: .leading)
            }
        }
    }

    private func picture(_ guide: PositionGuide) -> some View {
        Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
            .overlay {
                if showGuide {
                    Canvas { context, size in
                        let transform = CGAffineTransform(
                            scaleX: size.width / CGFloat(frame.image.width),
                            y: size.height / CGFloat(frame.image.height))
                        draw(guide, context: context, transform: transform)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: .infinity, maxHeight: 345)
            .accessibilityLabel("Unmirrored camera preview")
    }

    private func draw(_ guide: PositionGuide, context: GraphicsContext, transform: CGAffineTransform) {
        let target = guide.target.applying(transform)
        let outline = Path(ellipseIn: target)
        context.stroke(outline, with: .color(.black.opacity(0.55)), lineWidth: 4)
        context.stroke(outline, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
        guard let face = guide.face?.applying(transform) else { return }
        let color: Color = guide.cue == .aligned ? .green : .orange
        let border = Path(roundedRect: face, cornerRadius: 10)
        context.stroke(border, with: .color(.black.opacity(0.55)), lineWidth: 4)
        context.stroke(border, with: .color(color), lineWidth: 2)
        for eye in [frame.right, frame.left].compactMap({ $0 }) {
            context.stroke(Path(eye.box.applying(transform)), with: .color(.cyan), lineWidth: 2)
        }
        for point in reference?.eyes ?? [] {
            let center = point.applying(transform)
            let ring = Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
            context.stroke(ring, with: .color(.black.opacity(0.65)), lineWidth: 3)
            context.stroke(ring, with: .color(.white), lineWidth: 1.5)
        }
        drawArrow(guide.cue, from: face, to: target, in: context)
    }

    private func drawArrow(_ cue: PositionGuide.Cue, from face: CGRect, to target: CGRect, in context: GraphicsContext)
    {
        let start = CGPoint(x: face.midX, y: face.midY)
        let end = CGPoint(x: target.midX, y: target.midY)
        guard [.left, .right, .up, .down].contains(cue) else { return }
        let angle = atan2(end.y - start.y, end.x - start.x)
        var arrow = Path()
        arrow.move(to: start)
        arrow.addLine(to: end)
        for offset in [-0.55, 0.55] {
            arrow.move(to: end)
            arrow.addLine(to: CGPoint(x: end.x - 9 * cos(angle + offset), y: end.y - 9 * sin(angle + offset)))
        }
        context.stroke(arrow, with: .color(.black.opacity(0.65)), lineWidth: 6)
        context.stroke(arrow, with: .color(.white), lineWidth: 3)
    }

    private func stability(_ value: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.18))
                Capsule().fill(value == 1 ? Color.green : Color.accentColor)
                    .frame(width: proxy.size.width * value)
            }
        }.frame(height: 5)
            .accessibilityElement()
            .accessibilityLabel("Steady position")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }

    private func controls(_ guide: PositionGuide) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(reference == nil ? "Default outline" : "Saved position", systemImage: "viewfinder").bold()
            if let face = guide.face {
                let percent = 100 * face.height / CGFloat(frame.image.height)
                Text(AppText.format("Face height · %.0f%% of frame", percent)).monospacedDigit()
            }
            Text(frame.head?.description ?? AppText.text("Head pose unavailable")).monospacedDigit()
            if let head = reference?.head, guide.cue == .level {
                Text("Match · " + head.description).foregroundStyle(.secondary)
            } else if !guide.angleCheck {
                Text("Angled view · check the planned pose.")
            }
            Divider()
            let ready = guide.canPin && frame.hold == 1 && frame.blocker == nil
            stability(guide.canPin ? frame.hold : 0)
            Text(ready ? "Steady" : guide.canPin ? "Hold still with both eyes visible" : "Keep face inside the frame")
            HStack {
                Button(reference == nil ? "Remember position" : "Replace") { pin() }.disabled(!ready)
                if reference != nil { Button("Reset") { reset() } }
            }.controlSize(.small)
            Text("One reference per setup until quit. No image saved.").foregroundStyle(.secondary)
        }.font(.caption)
    }
}
