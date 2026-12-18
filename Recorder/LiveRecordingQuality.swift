import Foundation

/// A sample is advisory. It does not participate in target outcomes or verification.
enum LiveEyeCheck: String, Codable, Sendable {
    case clear = "Both eyes visible"
    case missing = "Face lost · return to the frame"
    case multiple = "Keep only one person in view"
    case eyes = "Check that both eyes are visible"
    case dark = "Too dark · check the light or lens"
    case bright = "Too bright · reduce glare"
    case contrast = "Low eye contrast · check the light"
    case blur = "Low detail · check focus"
    case uneven = "Uneven eye lighting · check the planned setup"
    case unavailable = "Image analysis unavailable"

    var serious: Bool {
        switch self {
        case .missing, .multiple, .eyes, .dark, .bright, .contrast: true
        default: false
        }
    }

}

struct LiveQualityState: Sendable {
    let checkImages: Bool
    var frames = 0
    var dropped = 0
    var gaps = 0
    var changes = 0
    var free: Int64?
    var queueFraction = 0.0
    var delay = 0.0
    var arrival: Double?
    var fps: Double?
    private var timestamps = [Double]()
    private(set) var brightness: UInt8?
    private(set) var sample: LiveEyeCheck?
    private(set) var sampledAt: Double?
    private(set) var streak = 0
    private(set) var inspected = 0
    private(set) var warnings = 0
    private(set) var unavailable = 0

    init(checkImages: Bool) { self.checkImages = checkImages }

    mutating func stored(_ frame: StoredFrame, quality: RecordingQuality, now: Double) {
        frames = frame.index + 1
        gaps = quality.gaps
        changes = quality.changes
        arrival = frame.hostSeconds
        delay = max(0, now - frame.hostSeconds)
        let time = Double(frame.presentationValue) / Double(frame.presentationTimescale)
        if let last = timestamps.last, time <= last { timestamps.removeAll(keepingCapacity: true) }
        timestamps.append(time)
        if timestamps.count > 31 { timestamps.removeFirst() }
        fps = nil
        if timestamps.count == 31, let first = timestamps.first, time > first {
            fps = 30 / (time - first)
        }
    }

    mutating func observe(_ result: LiveEyeCheck, at time: Double, brightness: UInt8? = nil) {
        guard checkImages, time.isFinite, time > (sampledAt ?? -.infinity) else { return }
        let continuous = sampledAt.map { time - $0 <= 1.5 } ?? false
        streak = result.serious ? (continuous && sample == result ? streak + 1 : 1) : 0
        self.brightness = brightness
        sample = result
        sampledAt = time
        inspected += 1
        if result == .unavailable { unavailable += 1 } else if result != .clear { warnings += 1 }
    }

    func current(at now: Double) -> LiveEyeCheck? {
        guard let sampledAt, (0..<2).contains(now - sampledAt) else { return nil }
        return sample
    }

    func problem(now: Double, start: Double) -> String? {
        if dropped + gaps + changes > 0 { return "Stream discontinuity · stop and repeat this take" }
        if now - (arrival ?? start) >= 1 { return "No recent stored frame · check the camera and disk" }
        if let free, free < 2 * RecordingSpace.reserve { return "Low disk space · finish this take soon" }
        if queueFraction >= 0.75 || delay >= 0.25 { return "Storage falling behind · check disk load" }
        if let fps, abs(fps - 30) > 1 { return "Check camera rate and system load" }
        return nil
    }
}

/// The writer offers one stored frame at a time. The host returns only an advisory result.
final class LiveRecordingQuality: @unchecked Sendable {
    private let lock = NSLock()
    private var state: LiveQualityState
    private let channel: QualityChannel?
    private var pending: (index: Int, time: Double)?
    private var lastRequest: Double?

    init(split: String, channel: QualityChannel? = nil) {
        self.channel = split == "test" ? nil : channel
        state = LiveQualityState(checkImages: self.channel != nil)
    }

    func snapshot() -> LiveQualityState {
        lock.withLock {
            if let channel, let pending {
                if let reply = channel.read(QualityChannel.Reply.self), reply.index == pending.index {
                    state.observe(reply.check, at: pending.time, brightness: reply.brightness)
                    self.pending = nil
                } else if hostSeconds() - pending.time >= 2 {
                    state.observe(.unavailable, at: pending.time)
                    self.pending = nil
                }
            }
            return state
        }
    }

    func drop() { lock.withLock { state.dropped += 1 } }

    func store(_ frame: StoredFrame, directory: URL, quality: RecordingQuality, queue: Double, free: Int64?) {
        let now = hostSeconds()
        lock.withLock {
            state.stored(frame, quality: quality, now: now)
            state.queueFraction = queue
            if let free { state.free = free }
            guard let channel, pending == nil, queue < 0.5, state.delay < 0.25,
                now - (lastRequest ?? -.infinity) >= 0.5
            else { return }
            lastRequest = now
            if channel.write(QualityChannel.Request(directory: directory, frame: frame)) {
                pending = (frame.index, frame.hostSeconds)
            } else {
                state.observe(.unavailable, at: frame.hostSeconds)
            }
        }
    }
}
