import Foundation

enum GazeReplay {
    private struct Output: Encodable {
        let right, left: CGPoint?
        let activity: GazeEventDetector.Reading
    }

    static func run(_ args: [String]) -> Never {
        do {
            guard args.count == 3, let mode = GazeStabilizer.Mode(rawValue: args[0]),
                let width = Int(args[1]), let height = Int(args[2]),
                (1...65536).contains(width), (1...65536).contains(height)
            else { throw LocalFailure("Supply a stabilization mode and display dimensions.") }
            var filter = GazeStabilizer(width: width, height: height, mode: mode)
            var detector = GazeEventDetector(width: width, height: height)
            var index = 0
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            while let line = readLine() {
                let frame = try decoder.decode(GazeStabilizer.Frame.self, from: Data(line.utf8))
                guard frame.right?.valid != false, frame.left?.valid != false else {
                    throw LocalFailure("Invalid gaze measurement.")
                }
                let estimate = filter.update(frame)
                let activity = detector.update(frame, index: index)
                index += 1
                var output = try encoder.encode(Output(right: estimate.right, left: estimate.left, activity: activity))
                output.append(10)
                try FileHandle.standardOutput.write(contentsOf: output)
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Invalid gaze replay input or output.\n".utf8))
            exit(1)
        }
    }
}
