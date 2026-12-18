import Foundation

extension CollectionTask {
    var recordingPlan: SessionPlan {
        SessionPlan(
            name: name, split: profile.split, seed: profile.seed,
            sourceSteps: completed == 0 ? nil : remaining)
    }

    var estimatedSeconds: Int {
        guard !remaining.isEmpty else { return 0 }
        if let remainingSeconds, remainingSeconds > 0,
            let scenario = recordingPlan.scenario, Double(remainingSeconds) > scenario.minimumSeconds
        {
            return remainingSeconds
        }
        return recordingPlan.suggestedSeconds
    }
}

/// Count completed scenarios separately from the coverage report's individual cells.
struct DashboardData {
    let total: Int
    let completed: Int
    let seconds: Double
    let measured: Int
    let byDay: [String: [LibrarySession]]
    let hdBytes: Int64
    let fullHDBytes: Int64
    var remaining: Int { total - completed }
    var percent: Int { total > 0 ? completed * 100 / total : 0 }
    var fraction: Double? { total > 0 ? Double(completed) / Double(total) : nil }

    init(rows: [LibrarySession] = [], tasks: [CollectionTask] = []) {
        total = tasks.count
        completed = tasks.count(where: { $0.remaining.isEmpty })
        let durations = rows.compactMap { row -> Double? in
            guard row.status == .complete || row.status == .partial, let value = row.duration,
                value.isFinite, value > 0, value <= 86400
            else { return nil }
            return value
        }
        measured = durations.count
        seconds = durations.reduce(0, +)
        byDay = Dictionary(grouping: rows.filter { $0.started.count >= 10 }) { String($0.started.prefix(10)) }
        let estimates = tasks.filter { !$0.remaining.isEmpty }.map(\.estimatedSeconds)
        hdBytes = Self.required(estimate: estimates, size: .hd)
        fullHDBytes = Self.required(estimate: estimates, size: .fullHD)
    }

    static func required(estimate: [Int], size: CaptureSize) -> Int64 {
        guard !estimate.isEmpty else { return 0 }
        return estimate.reduce(RecordingSpace.reserve) {
            $0 + (RecordingSpace.required(size: size, seconds: Double($1)) - RecordingSpace.reserve)
        }
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        guard seconds >= 1 else { return AppText.text("<1 s") }
        if seconds < 60, seconds.rounded() != seconds { return AppText.format("%.1f s", seconds) }
        let value = Int(seconds)
        if value < 60 { return AppText.format("%lld s", value) }
        if value < 3600 { return AppText.format("%lld min %lld s", value / 60, value % 60) }
        return AppText.format("%lld h %lld min", value / 3600, value / 60 % 60)
    }
}

struct ActivityMonth {
    let calendar: Calendar
    let first: Date
    let padding: Int
    let days: [String]

    init(date: Date, zone: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        calendar = cal
        let start = cal.dateInterval(of: .month, for: date)?.start ?? date
        first = start
        padding = (cal.component(.weekday, from: start) - firstWeekday + 7) % 7
        let prefix = String(start.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day()).prefix(7))
        days = (cal.range(of: .day, in: .month, for: start) ?? 1..<1).map { String(format: "%@-%02d", prefix, $0) }
    }
}

extension LibrarySession {
    var dashboardDetail: String {
        let date = started.prefix(19).replacingOccurrences(of: "T", with: " · ")
        let length = status != .invalid && status != .unknown ? duration.map(DashboardData.time) : nil
        return [date, AppText.text(split), lighting, length ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var dashboardStatus: String {
        if status == .invalid {
            return AppText.text(verificationFailure == nil ? "Needs review" : "Verification failed")
        }
        let result = AppText.text(
            verified ? "Verified" : status == .unknown ? "No verification report" : "Saved checks passed")
        if let missing, missing > 0 {
            return result + (paused ? " · " + AppText.text("Paused") : "") + " · "
                + AppText.format("%lld to repeat", missing)
        }
        return result
    }
}
