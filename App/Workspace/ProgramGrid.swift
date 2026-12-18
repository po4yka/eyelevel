import SwiftUI

struct ProgramGrid: View {
    let tasks: [CollectionTask]
    let profiles: [CollectionProfile]
    let select: (String) -> Void
    @State private var pose = ""

    private var scenarios: [RecordingScenario.Name] {
        RecordingScenario.Name.allCases.filter { name in tasks.contains { $0.name == name } }
    }

    var body: some View {
        let poses = Set(tasks.flatMap { $0.steps.map { $0.pose.rawValue } })
        Picker("Requested head pose", selection: $pose) {
            Text("All poses").tag("")
            ForEach(poses.sorted(), id: \.self) { Text(AppText.text($0.capitalized)).tag($0) }
        }
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
                GridRow {
                    Text("Light · Position · Distance")
                    ForEach(scenarios, id: \.self) { name in Text(name.title) }
                }.bold()
                ForEach(profiles) { profile in
                    GridRow {
                        Text(profile.label + " · " + AppText.text(profile.split))
                        ForEach(scenarios, id: \.self) { name in
                            cell(profile, name)
                        }
                    }
                }
            }.font(.caption).monospacedDigit().padding(.vertical, 6)
        }.onChange(of: poses) { if !poses.contains(pose) { pose = "" } }
    }

    @ViewBuilder private func cell(_ profile: CollectionProfile, _ name: RecordingScenario.Name) -> some View {
        if let item = tasks.first(where: { $0.profile.id == profile.id && $0.name == name }),
            let count = item.counts(pose: pose)
        {
            Button {
                select(item.id)
            } label: {
                Text("\(count.done) / \(count.total)").frame(maxWidth: .infinity).padding(5)
                    .background(
                        count.done == count.total
                            ? Color.green.opacity(0.20)
                            : count.done == 0 ? Color.secondary.opacity(0.09) : Color.orange.opacity(0.22),
                        in: RoundedRectangle(cornerRadius: 5)
                    )
            }.buttonStyle(.plain).help("Open in planner")
                .accessibilityLabel("\(profile.label), \(name.title), \(count.done) of \(count.total) accepted")
        } else {
            Text("—").accessibilityLabel("Not scheduled")
        }
    }
}
