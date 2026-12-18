import SwiftUI

struct GazePlot: View {
    let trace: GazeTrace
    let eye: GazeTrace.Eye
    let mode: Mode
    let radius: Double
    let aspect: Double
    var asynchronous = false
    enum Mode: String, CaseIterable {
        case heat = "Heat"
        case path = "Path"
        case both = "Overlay"
    }

    var body: some View {
        Canvas(rendersAsynchronously: asynchronous) { [mode, radius, aspect] context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(Color(red: 0.05, green: 0.09, blue: 0.165)))
            if mode != .path, let image = GazeHeat(trace, aspect: aspect, radius: radius).image() {
                context.draw(Image(decorative: image, scale: 1), in: bounds)
            }
            for fraction in [0.25, 0.5, 0.75] {
                var grid = Path()
                grid.move(to: CGPoint(x: size.width * fraction, y: 0))
                grid.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                grid.move(to: CGPoint(x: 0, y: size.height * fraction))
                grid.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                context.stroke(grid, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
            }
            if mode != .heat { Self.draw(trace, in: &context, size: size) }
        }
    }

    private static func draw(_ trace: GazeTrace, in context: inout GraphicsContext, size: CGSize) {
        guard let first = trace.vertices.first, let last = trace.vertices.last else { return }
        func scale(_ vertex: GazeTrace.Vertex) -> CGPoint {
            CGPoint(x: vertex.point.x * size.width, y: vertex.point.y * size.height)
        }
        var previous = scale(first)
        var paths = Array(repeating: Path(), count: 25)
        for vertex in trace.vertices {
            let point = scale(vertex)
            let fraction = (vertex.time - first.time) / max(0.000001, last.time - first.time)
            let i = Int(min(1, max(0, fraction)) * 24)
            paths[i].move(to: vertex.connected ? previous : point)
            paths[i].addLine(to: point)
            previous = point
        }
        for (i, path) in paths.enumerated() where !path.isEmpty {
            let color = Color(red: min(1, Double(i) / 12), green: 1, blue: min(1, Double(24 - i) / 12))
            context.stroke(path, with: .color(.black.opacity(0.65)), style: .init(lineWidth: 4, lineCap: .round))
            context.stroke(path, with: .color(color), style: .init(lineWidth: 2, lineCap: .round))
        }
        let start = Path(ellipseIn: CGRect(origin: scale(first), size: .zero).insetBy(dx: -8, dy: -8))
        let end = Path(ellipseIn: CGRect(origin: scale(last), size: .zero).insetBy(dx: -5, dy: -5))
        context.stroke(start, with: .color(.black), lineWidth: 4)
        context.stroke(start, with: .color(.cyan), lineWidth: 2)
        context.stroke(end, with: .color(.black), lineWidth: 3)
        context.fill(end, with: .color(.yellow))
    }
}
