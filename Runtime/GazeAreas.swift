import Foundation

struct GazeArea: Codable, Identifiable, Equatable {
    enum Shape: String, Codable, CaseIterable {
        case rectangle = "Rectangle"
        case ellipse = "Ellipse"
    }

    static let limit = 12
    static func layoutKey(_ display: [Int]) -> String { "areas.\(display[0])x\(display[1])" }
    var id = UUID()
    var name: String
    var bounds: CGRect
    var shape = Shape.rectangle

    static func box(from a: CGPoint, to b: CGPoint, size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        func normalized(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
        }
        let start = normalized(a)
        let end = normalized(b)
        let rect = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y))
        return rect.width >= 0.01 && rect.height >= 0.01 ? rect : nil
    }

    func contains(_ point: CGPoint) -> Bool {
        guard (bounds.minX...bounds.maxX).contains(point.x),
            (bounds.minY...bounds.maxY).contains(point.y)
        else { return false }
        guard shape == .ellipse else { return true }
        let x = (point.x - bounds.midX) * 2 / bounds.width
        let y = (point.y - bounds.midY) * 2 / bounds.height
        return x * x + y * y <= 1
    }

    static func load(_ data: Data) -> [Self] {
        guard let areas = try? JSONDecoder().decode([Self].self, from: data),
            areas.count <= limit, Set(areas.map(\.id)).count == areas.count,
            areas.allSatisfy({ area in
                let box = area.bounds
                return box.size.width >= 0.01 && box.size.height >= 0.01 && box.minX >= 0 && box.minY >= 0
                    && box.maxX <= 1 && box.maxY <= 1 && area.name.count <= 40
            })
        else { return [] }
        return areas
    }
}

struct GazeDistribution: Encodable {
    struct Row: Encodable {
        enum CodingKeys: CodingKey { case seconds, share, visits, first, fixations, fixedSeconds }
        var seconds = 0.0
        var share = 0.0
        var visits = 0
        var first: Double?
        var fixations = 0
        var fixedSeconds = 0.0
        private var lastFixation: Int?

        mutating func addFixation(_ event: Int, seconds: Double) {
            fixedSeconds += seconds
            if lastFixation != event {
                fixations += 1
                lastFixation = event
            }
        }
    }

    let rows: [Row]
    let transitions: [[Int]]
    let total: Double

    init(_ trace: GazeTrace, areas: [GazeArea], start: Double, events: [GazeEvent]) {
        let count = areas.count + 1
        var rows = Array(repeating: Row(), count: count)
        var changes = Array(repeating: Array(repeating: 0, count: count), count: count)
        var previous: Int?
        var lastTime = start
        var event = 0
        for vertex in trace.vertices where vertex.seconds > 0 {
            let region = areas.firstIndex { $0.contains(vertex.point) } ?? areas.count
            rows[region].seconds += vertex.seconds
            if !vertex.connected || previous != region {
                rows[region].visits += 1
                if rows[region].first == nil { rows[region].first = vertex.time - start }
                if vertex.connected, let previous { changes[previous][region] += 1 }
            }
            if vertex.connected, let previous {
                while event < events.count && events[event].end <= lastTime { event += 1 }
                if event < events.count, events[event].kind == .fixation,
                    events[event].start <= lastTime, events[event].end >= vertex.time
                {
                    for index in [previous, region] {
                        rows[index].addFixation(event, seconds: (vertex.time - lastTime) / 2)
                    }
                }
            }
            previous = region
            lastTime = vertex.time
        }
        if trace.seconds > 0 {
            for i in rows.indices { rows[i].share = min(1, rows[i].seconds / trace.seconds) }
        }
        self.rows = rows
        transitions = changes
        total = trace.seconds
    }
}
