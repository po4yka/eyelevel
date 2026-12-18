import SwiftUI

struct GazeSetupPicker: View {
    let calibration: GazeCalibration
    let library: SessionLibrary
    let draft: RecordingSetup
    @State private var entries = [GazeCatalog.Entry]()
    @State private var problem: String?
    @State private var loading = false
    var body: some View {
        DisclosureGroup("Adaptive calibration") {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "Choose the actual camera placement. Tracking matches the light once and keeps the selected map until stop."
                )
                if let root = library.root {
                    choices(root)
                } else {
                    Text("Choose a data folder in the session library.")
                }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                if !calibration.adaptive.isEmpty {
                    GazeSetupSummary(entries: calibration.adaptive)
                    Button("Use only the selected profile") { calibration.adaptive = [] }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: library.root) {
            entries = []
            problem = nil
        }
        .onChange(of: library.loading) {
            if library.loading {
                entries = []
                problem = nil
            }
        }
    }

    @ViewBuilder private func choices(_ root: URL) -> some View {
        Button("Find local calibration profiles") {
            loading = true
            problem = nil
            entries = []
            let rows = library.rows
            Task {
                defer { loading = false }
                do {
                    let found = try await GazeCatalog.scan(root: root, rows: rows)
                    guard library.root == root, !library.loading else { return }
                    entries = found
                    if found.isEmpty {
                        problem = AppText.text(
                            "Fit a personal profile from a training session with camera position and measured lighting."
                        )
                    }
                } catch { problem = error.localizedDescription }
            }
        }.disabled(loading || library.loading || library.problem != nil)
        if loading { ProgressView().controlSize(.small) }
        if !entries.isEmpty {
            if let match = entries.first(where: { $0.fit.matchesDraft(draft) && $0.saved.info.head != nil })
                ?? entries.first(where: { $0.fit.matchesDraft(draft) })
            {
                Button("Use placement from recording setup") { calibration.selectSetup(match, from: entries) }
            }
            Menu("Select camera placement") {
                ForEach(entries) { entry in
                    Button {
                        calibration.selectSetup(entry, from: entries)
                    } label: {
                        Text(
                            verbatim:
                                "\(entry.fit.gazeSetup) · \(entry.fit.scenario) · \(entry.fit.started) · \(entry.fit.camera.prefix(8))"
                        )
                    }
                }
            }
        }
    }
}

struct GazeSetupSummary: View {
    let entries: [GazeCatalog.Entry]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppText.format("Compatible maps: %lld", entries.count)).font(.headline)
            ForEach(entries) { item in
                Text(item.fit.gazeSetup)
                Text(
                    AppText.format(
                        "Face %.0f · Scene %.0f · Right − left %+.0f",
                        item.light.face, item.light.scene, item.light.horizontal)
                )
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
