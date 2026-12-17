import CoreMedia
import Foundation

/// Capture quality is independent of the hash of the saved pixels.
struct RecordingQuality {
    private var previous: CMTime?
    private var first: CMTime?
    private var layout: [Int]?
    private var effects: [String: Bool]?
    private(set) var gaps = 0
    private(set) var changes = 0
    private(set) var longest = 0.0

    mutating func observe(_ frame: StoredFrame) {
        let time = CMTime(value: frame.presentationValue, timescale: frame.presentationTimescale)
        if let previous {
            let interval = CMTimeSubtract(time, previous).seconds
            longest = max(longest, interval)
            if !interval.isFinite || interval <= 0 || interval > 1.6 * VirtualCamera.frameDuration.seconds {
                gaps += 1
            }
        } else {
            first = time
        }
        previous = time
        let current = [Int(frame.pixelFormat), frame.planes[0].width, frame.planes[0].height]
        if let layout, layout != current || effects != frame.effects { changes += 1 }
        layout = current
        effects = frame.effects
    }

    var span: Double {
        guard let first, let previous else { return 0 }
        return CMTimeSubtract(previous, first).seconds
    }
}

extension FrameStreamReader.Report {
    var intact: Bool { failed == 0 && frames > 0 }
    var continuous: Bool { frames > 1 && dropped == 0 && quality.gaps == 0 && quality.changes == 0 }
    var usable: Bool { intact && continuous }

    var captureReport: String {
        let fps = quality.span > 0 ? String(format: "%.3f", Double(frames - 1) / quality.span) : "not measured"
        let longest = String(format: "%.3f", 1000 * quality.longest)
        return [
            "integrity \(intact ? "PASS" : "FAIL"), capture \(continuous ? "PASS" : "FAIL")",
            "dropped \(dropped), irregular intervals \(quality.gaps), longest interval ms \(longest)",
            "format or effect changes \(quality.changes), presentation FPS \(fps)",
        ].joined(separator: "\n")
    }
}

enum RecordingSpace {
    static let reserve: Int64 = 1 << 30

    static func required(size: CaptureSize, seconds: Double) -> Int64 {
        let frames = Int64((seconds / VirtualCamera.frameDuration.seconds).rounded(.up))
        return Int64(size.width * size.height * 3 / 2) * frames + reserve
    }

    static func check(_ directory: URL, required: Int64) throws {
        try validate(available: available(directory), required: required)
    }

    static func available(_ directory: URL) throws -> Int64 {
        var volume = directory
        while !FileManager.default.fileExists(atPath: volume.path) {
            guard volume.path != "/" else { throw RecorderError.file("no recording volume") }
            volume.deleteLastPathComponent()
        }
        let values = try FileManager.default.attributesOfFileSystem(forPath: volume.path)
        guard let available = values[.systemFreeSize] as? NSNumber else {
            throw RecorderError.file("cannot check available disk space")
        }
        return available.int64Value
    }

    static func validate(available: Int64, required: Int64) throws {
        guard available >= required else {
            throw RecorderError.file("need \(required) bytes, only \(available) available")
        }
    }
}
