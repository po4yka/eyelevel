import Foundation

/// Why a frame gave no eye size.
enum EyeMiss: String, Error {
    case noFace = "with no face"
    case manyFaces = "with more than one face"
    case noLandmarks = "with no eye landmarks"
}

struct EyeObservations {
    private(set) var sizes: [EyeSize] = []
    private(set) var misses: [String: Int] = [:]
    var frames: Int { sizes.count + misses.values.reduce(0, +) }
    var oneFace: Int { sizes.count + misses[EyeMiss.noLandmarks.rawValue, default: 0] }

    mutating func record(_ size: EyeSize) { sizes.append(size) }

    mutating func failed(_ error: Error) {
        let reason = (error as? EyeMiss)?.rawValue ?? "Vision error: \(error.localizedDescription)"
        misses[reason, default: 0] += 1
    }

    func report(frameSize: CGSize) -> String {
        func median(_ value: (EyeSize) -> Double) -> String {
            FrameStatistics.percentile(sizes.map(value), 0.5).map { String(format: "%.1f", $0) } ?? "none"
        }
        return
            "frames \(Int(frameSize.width))x\(Int(frameSize.height)), \(frames) read, \(oneFace) with one face, \(sizes.count) with eye sizes, "
            + "medians in pixels: eye width \(median(\.eyeWidth)), pupil distance \(median(\.pupilDistance)), "
            + "box of the two eyes \(median { $0.box.width }) x \(median { $0.box.height })"
    }
}
