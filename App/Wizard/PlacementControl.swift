import SwiftUI

extension CameraPlacement {
    var summary: String {
        AppText.format("XYZ  %g / %g / %g mm   ·   YPR  %g° / %g° / %g°", x, y, z, yaw, pitch, roll)
    }
}

struct PlacementSummary: View {
    let placement: CameraPlacement

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(placement.source == .planned ? "Planned placement" : "Measured by operator", systemImage: "move.3d")
            Text(placement.summary).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

struct PlacementControl: View {
    @Binding var label: String
    @Binding var placement: CameraPlacement?
    let distance: Double?
    let root: URL?
    let camera: String
    var locked = false
    @State private var editing = false

    var body: some View {
        if let placement {
            PlacementSummary(placement: placement)
            if !placement.valid(for: label) { Text("Enter a camera position label.").foregroundStyle(.orange) }
        }
        if !locked {
            HStack {
                Button("Camera placement…", systemImage: "move.3d") { editing = true }
                if placement != nil {
                    Button("Clear placement") { placement = nil }
                }
            }.sheet(isPresented: $editing) {
                PlacementEditor(label: label, placement: placement, distance: distance, root: root, camera: camera) {
                    label = $0
                    placement = $1
                }.eyelevelWindow()
            }
        }
    }
}

extension CameraPlacement.Preset {
    fileprivate var title: String {
        switch self {
        case .upperLeft: "Upper left"
        case .above: "Above"
        case .upperRight: "Upper right"
        case .left: "Left 15°"
        case .front: "Front"
        case .right: "Right 15°"
        case .lowerLeft: "Lower left"
        case .below: "Below"
        case .lowerRight: "Lower right"
        case .farLeft: "Left 30°"
        case .farRight: "Right 30°"
        }
    }
}

private struct PlacementEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var inputs: [String]
    @State private var measured: Bool
    @State private var library = PlacementLibrary()
    @State private var problem: String?
    @State private var removal: PlacementLibrary.Entry?
    let distance: Double?
    let root: URL?
    let camera: String
    let apply: (String, CameraPlacement) -> Void

    init(
        label: String, placement: CameraPlacement?, distance: Double?, root: URL?, camera: String,
        apply: @escaping (String, CameraPlacement) -> Void
    ) {
        _name = State(initialValue: label)
        _inputs = State(initialValue: placement?.components.map { String($0) } ?? Array(repeating: "", count: 6))
        _measured = State(initialValue: placement?.source == .measured)
        self.distance = distance.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.root = root
        self.camera = camera
        self.apply = apply
    }

    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var value: CameraPlacement? {
        let numbers = inputs.compactMap {
            Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        }
        return CameraPlacement(source: measured ? .measured : .planned, values: numbers)
    }

    private var saved: [PlacementLibrary.Entry] { library.entries.filter { $0.camera == camera } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Camera placement").font(.title2.bold())
                Spacer()
                savedMenu
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    presets
                    fields
                }.padding(4)
            }
            Divider()
            feedback
            footer
        }.padding(18).frame(width: 520, height: 510)
            .onAppear {
                if let root {
                    do { library = try PlacementLibrary.load(root) } catch { explain(error) }
                }
            }
            .confirmationDialog(
                "Remove this saved placement?",
                isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
            ) { entry in
                Button("Remove", role: .destructive) { save { $0.entries.removeAll { $0.id == entry.id } } }
            } message: { entry in
                Text(entry.label)
            }
    }

    @ViewBuilder private var feedback: some View {
        if let problem {
            Text(AppText.text(problem)).foregroundStyle(.red).lineLimit(2).help(problem)
        } else {
            if let existing = saved.first(where: { $0.label == label }) {
                Text(
                    existing.placement == value
                        ? "Saved for this camera" : "Use a new name to save a different placement."
                ).font(.caption)
            }
            if root == nil || camera.isEmpty {
                Text("Select a local data folder and camera to save placements.").font(.caption)
            }
        }
    }

    private func explain(_ error: Error) {
        if case RecorderError.file(let message) = error {
            problem = message
        } else {
            problem = error.localizedDescription
        }
    }

    private var savedMenu: some View {
        Menu("Saved placements") {
            ForEach(saved) { entry in
                Button(entry.label + " · " + entry.placement.summary) { load(entry.label, entry.placement) }
            }
            Divider()
            Menu("Remove placement") {
                ForEach(saved) { entry in Button(entry.label) { removal = entry } }
            }
        }.fixedSize().disabled(saved.isEmpty)
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("View from the seat").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 6) {
                ForEach(CameraPlacement.Preset.allCases.prefix(9), id: \.self) { preset in
                    presetButton(preset)
                }
            }
            HStack {
                presetButton(.farLeft)
                presetButton(.farRight)
            }
            Text(
                AppText.format(
                    "Presets aim at the screen center line at %.0f mm. Check all values before applying.",
                    distance ?? 600)
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func presetButton(_ preset: CameraPlacement.Preset) -> some View {
        let pose = preset.placement(at: distance ?? 600)
        let selected = pose != nil && pose == value
        return Button {
            if let pose { load(preset.rawValue, pose) }
        } label: {
            Text(LocalizedStringKey(preset.title)).frame(maxWidth: .infinity)
                .padding(.vertical, 7).background(
                    selected ? InterfaceStyle.badge : Color.secondary.opacity(0.10), in: InterfaceStyle.selection
                )
                .foregroundStyle(selected ? Color.white : Color.primary)
        }.buttonStyle(.plain).disabled(pose == nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Camera position", text: $name)
            Text("Offsets from screen center in mm. Positive axes point right, up and toward you.").font(.callout)
            row(["X", "Y", "Z"], start: 0)
            Text("Optical axis in degrees. Positive yaw points right, pitch up and roll clockwise from your seat.")
                .font(.callout)
            row(["Yaw", "Pitch", "Roll"], start: 3)
            Toggle("I measured these offsets and angles", isOn: $measured)
            if let value, let distance, let range = value.rangeMM(eyeDistance: distance) {
                Text(AppText.format("Estimated lens to eyes · %.0f mm with eyes centered", range)).font(.caption)
            }
            if value == nil {
                Text("Use ±5000 mm, yaw and pitch inside ±90°, roll up to ±180°.").font(.caption).foregroundStyle(
                    .secondary)
            } else if value?.valid(for: label) != true {
                Text("Enter a camera position label.").foregroundStyle(.orange)
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func row(_ names: [String], start: Int) -> some View {
        HStack {
            ForEach(names.indices, id: \.self) { i in
                let title = LocalizedStringKey(names[i])
                Text(title)
                TextField(
                    title,
                    text: Binding(
                        get: { inputs[start + i] },
                        set: {
                            inputs[start + i] = $0
                            measured = false
                        })
                ).labelsHidden()
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Save placement") {
                guard let value else { return }
                save { $0.entries.append(.init(camera: camera, label: label, placement: value)) }
            }.disabled(
                root == nil || camera.isEmpty || value?.valid(for: label) != true
                    || saved.contains { $0.label == label })
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Apply") {
                if let value {
                    apply(label, value)
                    dismiss()
                }
            }.disabled(value?.valid(for: label) != true).keyboardShortcut(.defaultAction)
        }
    }

    private func load(_ label: String, _ pose: CameraPlacement) {
        name = label
        inputs = pose.components.map { $0 == 0 ? "0" : String($0) }
        measured = pose.source == .measured
    }

    private func save(_ change: (inout PlacementLibrary) -> Void) {
        guard let root else { return }
        var next = library
        change(&next)
        do {
            try next.save(root, replacing: library)
            library = next
            problem = nil
        } catch { explain(error) }
    }
}
