import SwiftUI

extension GazeArea {
    static var halves: [GazeArea] {
        [
            GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1)),
            GazeArea(name: "Right", bounds: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)),
        ]
    }

    static func tint(_ index: Int) -> Color {
        Color(hue: (Double(index) * 0.618 + 0.48).truncatingRemainder(dividingBy: 1), saturation: 0.68, brightness: 1)
    }

    func title(_ index: Int) -> String {
        "\(index + 1) · " + (name.isEmpty ? "Untitled" : name)
    }
}

struct AreaEditor: View {
    @Binding var areas: [GazeArea]
    @Binding var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Area", selection: $selection) {
                    Text("Draw new area").tag(UUID?.none)
                    ForEach(areas.indices, id: \.self) { i in
                        Text(areas[i].title(i)).tag(Optional(areas[i].id))
                    }
                }
                if areas.isEmpty {
                    Button("Split in two") {
                        areas = GazeArea.halves
                        selection = areas.first?.id
                    }
                } else {
                    Button("New area", systemImage: "plus") { selection = nil }
                        .disabled(areas.count >= GazeArea.limit || selection == nil)
                }
            }
            if let i = areas.firstIndex(where: { $0.id == selection }) {
                controls(i)
                Text("Drag to replace the selected outline. The first matching area takes priority.")
            } else {
                Text(
                    areas.count < GazeArea.limit
                        ? "Drag on the map to draw an area." : "Area limit reached. Select an area to edit or delete.")
            }
            Text("Layouts are saved locally for this display resolution.").foregroundStyle(.secondary)
        }.font(.callout)
    }

    private func controls(_ i: Int) -> some View {
        HStack {
            TextField(
                "Name",
                text: Binding(
                    get: { areas.indices.contains(i) ? areas[i].name : "" },
                    set: { value in
                        guard areas.indices.contains(i) else { return }
                        areas[i].name = String(value.prefix(40))
                    }))
            Picker("Shape", selection: $areas[i].shape) {
                ForEach(GazeArea.Shape.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }.labelsHidden().fixedSize()
            Button("Higher priority", systemImage: "arrow.up") { areas.swapAt(i, i - 1) }
                .disabled(i == 0)
            Button("Lower priority", systemImage: "arrow.down") { areas.swapAt(i, i + 1) }
                .disabled(i + 1 == areas.count)
            Button("Delete area", systemImage: "trash", role: .destructive) {
                selection = nil
                areas.remove(at: i)
            }
        }.labelStyle(.iconOnly)
    }
}

struct AreaOverlay: View {
    @Binding var areas: [GazeArea]
    @Binding var selection: UUID?
    @GestureState private var preview: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let items = areas
            let selected = items.firstIndex { $0.id == selection }
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(items.indices, id: \.self) { i in
                    outline(items[i], index: i, size: size, selected: selected == i)
                }
                if let preview, selected == nil, items.count < GazeArea.limit {
                    outline(GazeArea(name: "", bounds: preview), index: items.count, size: size, selected: true)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .updating($preview) { value, state, _ in
                        state = GazeArea.box(from: value.startLocation, to: value.location, size: size)
                    }
                    .onEnded { value in
                        guard let box = GazeArea.box(from: value.startLocation, to: value.location, size: size) else {
                            return
                        }
                        if let selected {
                            areas[selected].bounds = box
                        } else if items.count < GazeArea.limit {
                            let area = GazeArea(name: "Area \(items.count + 1)", bounds: box)
                            areas.append(area)
                            selection = area.id
                        }
                    })
        }
    }

    private func outline(_ area: GazeArea, index: Int, size: CGSize, selected: Bool) -> some View {
        let box = (selected ? preview ?? area.bounds : area.bounds)
            .applying(CGAffineTransform(scaleX: size.width, y: size.height))
        let color = GazeArea.tint(index)
        let path = area.shape == .ellipse ? Path(ellipseIn: box) : Path(box)
        return ZStack(alignment: .topLeading) {
            path.fill(color.opacity(selected ? 0.13 : 0.05))
            path.stroke(.black.opacity(0.7), lineWidth: selected ? 4 : 3)
            path.stroke(color, lineWidth: selected ? 2.5 : 1.5)
            Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.black)
                .padding(.horizontal, 5).background(color, in: Capsule())
                .position(x: min(size.width - 13, box.minX + 13), y: min(size.height - 10, box.minY + 10))
        }
    }
}
