import Foundation

struct RecordingLimits {
    // Bound the in-memory plan and prevent an infinite capture or a timer overflow.
    static let maxTargets = 10_000
    let seconds: Double
    let targets: Int?

    init?(seconds: String, targets: String?) {
        guard let duration = Double(seconds), duration.isFinite, duration > 0, duration <= 86400 else { return nil }
        self.seconds = duration
        if let targets {
            guard let count = Int(targets), (1...Self.maxTargets).contains(count) else { return nil }
            self.targets = count
        } else {
            self.targets = nil
        }
    }

    /// The wizard publishes in the recorder. The Python launcher publishes after its own verification.
    func checkDay(arguments: [String]) throws {
        for flag in ["--session-day", "--capture-day"] {
            guard let index = arguments.firstIndex(of: flag) else { continue }
            guard let day = arguments.dropFirst(index + 1).first else {
                throw RecorderError.file("Missing capture day.")
            }
            try GuidedCatalog.checkDay(day, seconds: seconds)
        }
    }

    /// Check the physical path, including a symbolic link above a directory that does not exist yet.
    static func directory(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw RecorderError.file("use an absolute directory without parent references")
        }
        let manager = FileManager.default
        var root = URL(fileURLWithPath: "/", isDirectory: true)
        for part in path.split(separator: "/") {
            root.appendPathComponent(String(part), isDirectory: true)
            if manager.fileExists(atPath: root.path) {
                root = root.resolvingSymlinksInPath()
            } else if (try? manager.destinationOfSymbolicLink(atPath: root.path)) != nil {
                throw RecorderError.file("broken symbolic link")
            }
        }
        try checkLocal(root)
        var ancestor = root
        while true {
            if manager.fileExists(atPath: ancestor.appendingPathComponent(".git").path) {
                guard root.pathComponents.dropFirst(ancestor.pathComponents.count).first == "data" else {
                    throw RecorderError.file("use data/ inside a checkout")
                }
                try checkIgnored(root, checkout: ancestor)
                break
            }
            if ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
        return root
    }

    private static func checkLocal(_ directory: URL) throws {
        var existing = directory
        while !FileManager.default.fileExists(atPath: existing.path) {
            guard existing.path != "/" else { throw RecorderError.file("cannot check recording volume") }
            existing.deleteLastPathComponent()
        }
        let values = try existing.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
        try validate(directory, volume: values)
    }

    static func validate(_ directory: URL, volume: URLResourceValues) throws {
        guard directory.pathComponents.contains("data"), isLocal(directory, volume: volume)
        else { throw RecorderError.file("use a local data/ directory outside cloud storage") }
    }

    static func isLocal(_ url: URL, volume: URLResourceValues) -> Bool {
        volume.volumeIsLocal == true && volume.isUbiquitousItem != true && !isSyncPath(url)
    }

    private static func isSyncPath(_ directory: URL) -> Bool {
        let providers = ["cloudstorage", "mobile documents", "dropbox", "onedrive", "google drive", "icloud drive"]
        return directory.pathComponents.contains { part in
            providers.contains { part.lowercased().hasPrefix($0) }
        }
    }

    private static func checkIgnored(_ directory: URL, checkout: URL) throws {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        check.arguments = ["-C", checkout.path, "check-ignore", "--quiet", "--", directory.path + "/"]
        check.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else {
            throw RecorderError.file("Git must ignore the recording directory")
        }
    }
}

/// All capture callbacks and queued audio writes share this monotonic cutoff.
final class RecordingWindow: @unchecked Sendable {
    let start: Double
    private let lock = NSLock()
    private var cutoff: Double
    var deadline: Double { lock.withLock { cutoff } }

    enum PauseAction { case wait, close, fail }

    func pauseAction(request: Double, now: Double, lastFrame: Double?, onset: Double?) -> PauseAction {
        if let lastFrame, lastFrame >= (onset ?? start) { return .close }
        return now - request > 1 || !contains(now) ? .fail : .wait
    }

    func pause(at time: Double) -> Int {
        lock.withLock {
            let remaining = max(0, cutoff - max(time, start))
            cutoff = min(cutoff, time)
            return Int(remaining.rounded(.down))
        }
    }

    func stop(at time: Double) {
        lock.withLock { cutoff = min(cutoff, time) }
    }

    init(start: Double, seconds: Double) {
        self.start = start
        cutoff = start + seconds
    }

    enum Action { case end, interrupt, advance }

    func action(at time: Double, isKeyWindow: Bool) -> Action {
        guard contains(time) else { return .end }
        return isKeyWindow ? .advance : .interrupt
    }

    func contains(_ time: Double) -> Bool { time >= start && time < deadline }
}
