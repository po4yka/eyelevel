import CryptoKit
import Foundation

/// The display that showed the targets, and the clock of the frames. A later step needs them to make a gaze label from a screen position.
struct TargetSession: Codable, Equatable {
    let sessionID: UUID
    enum SymbolStyle: String, Codable { case arrow = "arrow-v1" }
    var symbolStyle: SymbolStyle?
    var timingSource = TargetTiming.source
    var scenario: RecordingScenario?
    let displayName: String
    let widthPoints: Double
    let heightPoints: Double
    /// The height of the camera housing at the top of the screen. A target center is at `topInsetPoints + y * (heightPoints - topInsetPoints)` from the top.
    let topInsetPoints: Double
    /// The pixels of the display mode.
    let widthPixels: Int
    let heightPixels: Int
    /// The size that the display reports. It is not a calibration.
    let widthMillimeters: Double
    let heightMillimeters: Double
    /// The outer diameter of the symbol.
    let symbolPoints: Double
    /// True when the presentation timestamps of the frames and the times of the events are on one clock.
    let captureTimestampsOnHostClock: Bool
}

/// One line of `targets.jsonl`: the session on the first line, then the events, then the count of events on the last line.
struct TargetLine: Codable, Equatable {
    var session: TargetSession?
    var event: TargetEvent?
    var end: Int?
}

/// Writes the target events of one session. One thread calls it.
final class TargetLog {
    static let file = "targets.jsonl"

    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var hash = SHA256()
    private var events = 0
    private var onset: Double?
    private var pendingRemoval: TargetEvent?

    init(directory: URL, session: TargetSession) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        handle = try createRecordingFile(directory.appendingPathComponent(Self.file))
        encoder.outputFormatting = .sortedKeys
        try write(TargetLine(session: session))
    }

    func append(_ event: TargetEvent) throws {
        try flushRemoval()
        if event.kind == .answered || event.kind == .interrupted {
            // The last answer or interruption can precede delivery of the first frame for a target.
            pendingRemoval = event
        } else {
            onset = event.timing?.presentedSeconds
            try write(TargetLine(event: event))
        }
        events += 1
    }

    private func flushRemoval(boundary: (lastFrame: Double, cutoff: Double)? = nil) throws {
        guard var event = pendingRemoval else { return }
        if let boundary, let onset, onset > boundary.lastFrame {
            event.captureCutoffSeconds = boundary.cutoff
        }
        try write(TargetLine(event: event))
        pendingRemoval = nil
    }

    /// A failed capture has no complete target log.
    func abort() {
        try? handle.close()
    }

    /// Writes the end record. A log that stopped before its end does not have it.
    @discardableResult
    func close(boundary: (lastFrame: Double, cutoff: Double)? = nil) throws -> String {
        try flushRemoval(boundary: boundary)
        let endOffset = try handle.offset()
        do {
            try write(TargetLine(end: events))
            try closeRecordingFile(handle)
        } catch {
            try? handle.truncate(atOffset: endOffset)
            throw error
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func write(_ line: TargetLine) throws {
        var data = try encoder.encode(line)
        data.append(0x0A)
        try handle.write(contentsOf: data)
        hash.update(data: data)
    }

    struct Contents {
        let session: TargetSession
        let events: [TargetEvent]
        let digest: String
    }

    /// Gives an error for a log that is not complete.
    static func read(directory: URL) throws -> Contents {
        var hash = SHA256()
        let decoder = JSONDecoder()
        var session: TargetSession?
        var events: [TargetEvent] = []
        var ended = false
        try RecordingLines.read(directory.appendingPathComponent(file)) { bytes in
            guard !ended, bytes.count < (session == nil ? 131072 : 8192) else {
                throw RecorderError.file("invalid target record")
            }
            hash.update(data: bytes)
            hash.update(data: Data([10]))
            let line = try decoder.decode(TargetLine.self, from: bytes)
            switch (line.session, line.event, line.end) {
            case (let header?, nil, nil) where session == nil:
                guard header.timingSource == TargetTiming.source, header.captureTimestampsOnHostClock,
                    header.widthPoints > 0, header.heightPoints > header.topInsetPoints, header.topInsetPoints >= 0,
                    header.widthPixels > 0, header.heightPixels > 0, header.symbolPoints > 0
                else { throw RecorderError.file("invalid display geometry") }
                guard header.scenario != nil || bytes.count < 8192 else { throw RecorderError.file("oversized header") }
                try header.scenario?.validate()
                session = header
            case (nil, let event?, nil) where session != nil:
                guard events.count < 2 * RecordingLimits.maxTargets,
                    valid(event, after: events.last, index: events.count / 2, scenario: session?.scenario)
                else { throw RecorderError.file("invalid target event") }
                events.append(event)
            case (nil, nil, let count?) where session != nil:
                guard count == events.count, events.last?.kind != .shown else {
                    throw RecorderError.file("incomplete target sequence")
                }
                ended = true
            default: throw RecorderError.file("invalid target log")
            }
        }
        guard let session, ended else { throw RecorderError.file("the target log is not complete") }
        return Contents(
            session: session, events: events, digest: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func onGrid(_ value: Double) -> Bool {
        FixationPlan.positions.contains { abs($0 - value) < 1e-12 }
    }

    private static func valid(
        _ event: TargetEvent, after previous: TargetEvent?, index: Int, scenario: RecordingScenario?
    ) -> Bool {
        if let scenario {
            guard scenario.steps.indices.contains(index), scenario.steps[index].target == event.target else {
                return false
            }
        } else if !onGrid(event.target.x) || !onGrid(event.target.y) {
            return false
        }
        guard let timing = event.timing, timing.valid(after: event.hostSeconds),
            event.hostSeconds >= (previous?.timing?.presentedSeconds ?? 0), event.target.index == index,
            timing.presentedSeconds > (previous?.timing?.presentedSeconds ?? 0),
            timing.requestedSeconds >= (previous?.timing?.confirmedSeconds ?? 0),
            (event.kind == .answered) == (event.answer != nil)
        else { return false }
        guard validCutoff(event, after: previous) else { return false }
        if event.kind == .shown {
            guard let previous else { return true }
            guard let removed = previous.timing else { return false }
            return previous.kind != .shown && previous.kind != .ended
                && event.hostSeconds >= removed.presentedSeconds + FixationPlan.pause
        }
        guard let previous, previous.kind == .shown, previous.target == event.target, let shown = previous.timing else {
            return false
        }
        return validFinish(event, shown: shown, step: scenario?.steps[index])
    }

    private static func validCutoff(_ event: TargetEvent, after previous: TargetEvent?) -> Bool {
        guard previous?.captureCutoffSeconds == nil else { return false }
        guard let cutoff = event.captureCutoffSeconds else { return true }
        guard let previous, previous.hostSeconds < cutoff else { return false }
        switch event.kind {
        case .ended: return cutoff <= event.hostSeconds
        case .answered, .interrupted: return event.hostSeconds < cutoff
        default: return false
        }
    }

    private static func validFinish(_ event: TargetEvent, shown: TargetTiming, step: ScenarioStep?) -> Bool {
        let timed = (step?.seconds ?? 0) > 0
        let expired = event.hostSeconds >= shown.presentedSeconds + (step?.duration ?? FixationPlan.timeout)
        switch event.kind {
        case .answered: return !timed && !expired
        case .completed: return timed && expired
        case .timeout: return !timed && expired
        case .interrupted, .ended: return true
        case .shown: return false
        }
    }
}
