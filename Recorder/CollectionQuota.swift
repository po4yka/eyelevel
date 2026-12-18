import Foundation

struct CollectionQuota: Codable, Equatable {
    var visits = 1
    var days = 1

    var valid: Bool { (1...10).contains(visits) && days > 0 && days <= visits }

    private final class Resource {}

    static func starter(camera: String) throws -> [CollectionProfile] {
        guard let url = Bundle(for: Resource.self).url(forResource: "StarterGoals", withExtension: "json") else {
            throw RecorderError.file("Missing starter goals.")
        }
        let goals = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        var profiles = [CollectionProfile]()
        for goal in goals {
            let fields = goal.components(separatedBy: ":")
            guard (2...4).contains(fields.count), let name = RecordingScenario.Name(rawValue: fields[1]),
                name.splits.contains(fields[0])
            else { throw RecorderError.file("Invalid starter goal.") }
            let quota = Self(
                visits: fields.count > 2 ? Int(fields[2]) ?? 0 : 1,
                days: fields.count > 3 ? Int(fields[3]) ?? 0 : 1)
            if !profiles.contains(where: { $0.split == fields[0] }) {
                profiles.append(CollectionProfile(camera: camera, split: fields[0], scenarios: [], quotas: [:]))
            }
            guard let i = profiles.firstIndex(where: { $0.split == fields[0] }), quota.valid,
                !profiles[i].scenarios.contains(name)
            else { throw RecorderError.file("Invalid starter quota.") }
            profiles[i].scenarios.append(name)
            profiles[i].quotas?[name.rawValue] = quota
        }
        guard !profiles.isEmpty else { throw RecorderError.file("Empty starter goals.") }
        return profiles
    }

    /// One cell per task, pose and target. The order and orientation can change between rounds.
    private struct Cell: Hashable {
        let task: ScenarioStep.Task
        let pose: ScenarioStep.Pose
        let x, y: Double

        init(_ step: ScenarioStep) {
            task = step.task
            pose = step.pose
            x = step.target.x
            y = step.target.y
        }
    }

    struct Progress {
        var done = Set<Int>()
        var available = Set<Int>()
    }

    func progress(_ steps: [ScenarioStep], dates: [Int: Set<String>], today: String) -> Progress {
        var result = Progress()
        for group in Dictionary(grouping: steps.indices, by: { Cell(steps[$0]) }).values {
            let observed = Set(group.flatMap { dates[$0] ?? [] })
            let missingDays = max(0, days - observed.count)
            let accepted = group.filter { dates[$0]?.isEmpty == false }
            let credited = Set(accepted.prefix(max(0, group.count - missingDays)))
            result.done.formUnion(credited)
            let future = max(0, missingDays - (observed.contains(today) ? 0 : 1))
            let pending = group.filter { !credited.contains($0) }
            result.available.formUnion(pending.dropLast(future))
        }
        return result
    }
}
