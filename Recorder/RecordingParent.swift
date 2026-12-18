import Foundation

/// A wizard launches its recorder directly. An independent CLI recording has no owner.
enum RecordingParent {
    static let key = "EYELEVEL_RECORDING_PARENT"
    private static let owner = ProcessInfo.processInfo.environment[key].flatMap(Int32.init)

    static func prepare() throws {
        if owner != nil { signal(SIGPIPE, SIG_IGN) }
        try check()
    }

    static func check() throws {
        if hasExited { throw RecorderError.file("The recording wizard closed.") }
    }

    static var hasExited: Bool {
        exited(owner: owner, parent: getppid())
    }

    static func exited(owner: Int32?, parent: Int32) -> Bool {
        guard let owner else { return false }
        return owner != parent
    }
}
