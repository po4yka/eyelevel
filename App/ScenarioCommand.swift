import Foundation

enum ScenarioCommand {
    static func handle(_ arguments: [String]) {
        let modes = ["--plan-scenario", "--rehearse-scenario", "--scenario"].filter(arguments.contains)
        guard let mode = modes.first else { return }
        do {
            guard modes.count == 1, arguments.contains("--record") == (mode == "--scenario"),
                let plan = try RecordingScenario.parse(arguments, flag: mode)
            else { throw RecorderError.file("select one scenario mode") }
            if mode == "--scenario" { return }
            if mode == "--rehearse-scenario" {
                FixationRecording.run(nil, session: nil, targets: plan.steps.count, scenario: plan)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(plan) + Data([10]))
            exit(0)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
    }
}
